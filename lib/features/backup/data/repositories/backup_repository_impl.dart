import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:path/path.dart' as p;

import '../../domain/entities/backup_frequency.dart';
import '../../domain/entities/backup_status.dart';
import '../../domain/repositories/backup_repository.dart';
import '../datasources/backup_local_data_source.dart';
import '../datasources/backup_remote_data_source.dart';
import '../datasources/backup_scheduler.dart';
import '../models/backup_manifest.dart';

class BackupRepositoryImpl implements BackupRepository {
  BackupRepositoryImpl({
    required BackupLocalDataSource local,
    required BackupRemoteDataSource remote,
    required BackupScheduler scheduler,
    required int schemaVersion,
    required Future<Directory> Function() tempDirectory,
    required Future<File> Function() restoreStagingFile,
    required AppDatabase Function(File file) openDatabase,
    Future<bool> Function()? mayWrite,
    DateTime Function()? clock,
  })  : _local = local,
        _mayWrite = mayWrite ?? _always,
        _remote = remote,
        _scheduler = scheduler,
        _schemaVersion = schemaVersion,
        _tempDirectory = tempDirectory,
        _restoreStagingFile = restoreStagingFile,
        _openDatabase = openDatabase,
        _now = clock ?? DateTime.now;

  final BackupLocalDataSource _local;
  final BackupRemoteDataSource _remote;
  final BackupScheduler _scheduler;
  final int _schemaVersion;
  final Future<Directory> Function() _tempDirectory;
  final Future<File> Function() _restoreStagingFile;
  final AppDatabase Function(File file) _openDatabase;
  final DateTime Function() _now;

  /// False once another phone has taken over the account: this phone must
  /// never upload over the new phone's backup.
  final Future<bool> Function() _mayWrite;

  static Future<bool> _always() async => true;

  /// Fold the deltas into a fresh snapshot once there are this many...
  static const int maxDeltas = 30;

  /// ...or once they add up to more than this share of the snapshot, so a
  /// restore never downloads much more than one snapshot's worth.
  static const double maxDeltaRatio = 0.5;

  /// Name of the uncompressed whole-file backup written by older versions.
  static const String legacyFileName = AppDatabase.dbFileName;

  // ---------------------------------------------------------------------------
  // Status and settings
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<BackupStatus> getStatus() => _guard(() async => BackupStatus(
        frequency: await _local.getFrequency(),
        lastSuccessAt: await _local.getLastSuccessAt(),
        lastUploadBytes: await _local.getLastUploadBytes(),
        totalBackupBytes: await _local.getTotalBytes(),
        pendingChanges: await _local.countPendingChanges(),
      ), DatabaseFailure.new);

  @override
  ResultVoid setFrequency(BackupFrequency frequency) => _guard(() async {
        await _local.setFrequency(frequency);
        if (frequency == BackupFrequency.manual) {
          await _scheduler.cancel();
        } else if (await _local.getAccountEmail() != null) {
          await _scheduler.schedule();
        }
      }, DatabaseFailure.new);

  @override
  ResultVoid enableAutoBackup({required String accountEmail}) => _guard(() async {
        await _local.setAccountEmail(accountEmail);
        if (await _local.getFrequency() != BackupFrequency.manual) {
          await _scheduler.schedule();
        }
      }, DatabaseFailure.new);

  @override
  ResultVoid disableAutoBackup() => _guard(() async {
        await _scheduler.cancel();
        await _local.setAccountEmail(null);
      }, DatabaseFailure.new);

  // ---------------------------------------------------------------------------
  // Backup
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<BackupOutcome> backUpIfDue() async {
    try {
      // Signed out, or never connected Drive: nothing to back up to.
      if (await _local.getAccountEmail() == null) return Success(BackupSkipped());
      final frequency = await _local.getFrequency();
      final due = frequency.isDue(lastSuccessAt: await _local.getLastSuccessAt(), now: _now());
      if (!due) return Success(BackupSkipped());
    } catch (e) {
      return Error(DatabaseFailure(e.toString()));
    }
    return _runLocked();
  }

  @override
  ResultFuture<BackupOutcome> backUpNow() => _runLocked();

  ResultFuture<BackupOutcome> _runLocked() async {
    if (!await _mayWrite()) return Success(BackupSkipped());
    final now = _now();
    if (!await _local.tryAcquireLock(now)) return Success(BackupSkipped());
    try {
      return Success(await _upload(now));
    } catch (e) {
      return Error(DriveFailure('Backup failed: $e'));
    } finally {
      await _local.releaseLock();
    }
  }

  Future<BackupOutcome> _upload(DateTime now) async {
    // Read what is pending *before* anything is uploaded: rows changed while
    // the upload runs get a higher sequence and stay pending for next time.
    final pending = await _local.readPendingChanges();
    final remote = await _remote.readManifest();
    final manifest = remote?.manifest;

    final needsSnapshot = manifest == null ||
        manifest.format != BackupManifest.currentFormat ||
        manifest.schemaVersion != _schemaVersion ||
        manifest.generation != await _local.getGeneration() ||
        // Drive holds deltas this database never saw, or lost some it did:
        // appending would leave a gap or a fork, so start a new chain.
        manifest.deltas.length != await _local.getAppliedDeltas() ||
        manifest.deltas.length >= maxDeltas ||
        manifest.deltaBytes > manifest.snapshot.sizeBytes * maxDeltaRatio;

    if (needsSnapshot) {
      return _uploadSnapshot(now, pending, previousManifestId: remote?.fileId);
    }

    if (pending.rows.isEmpty) {
      // Like WhatsApp's "nothing new": counts as a successful backup.
      await _local.recordSuccess(at: now, uploadedBytes: 0, totalBytes: manifest.totalBytes);
      return BackupUploaded(uploadedBytes: 0, wasFullSnapshot: false);
    }

    return _uploadDelta(now, pending, manifest, remote!.fileId);
  }

  Future<BackupOutcome> _uploadDelta(
    DateTime now,
    PendingChanges pending,
    BackupManifest manifest,
    String manifestFileId,
  ) async {
    final index = manifest.deltas.length;
    final delta = BackupDelta(
      format: BackupManifest.currentFormat,
      schemaVersion: _schemaVersion,
      generation: manifest.generation,
      index: index,
      changes: await _local.readRows(pending.rows),
    );
    final bytes = gzip.encode(utf8.encode(jsonEncode(delta.toJson())));
    final name = 'delta_${manifest.generation}_${index.toString().padLeft(4, '0')}.json.gz';
    final fileId = await _remote.upload(name, bytes);

    final updated = manifest.withDelta(
      BackupFileRef(fileId: fileId, name: name, sizeBytes: bytes.length, createdAt: now),
      now,
    );
    // The manifest write is the commit point: until it lands, the new delta
    // is an unreferenced file and the old manifest still describes a
    // complete backup.
    final manifestBytes = await _writeManifest(updated, existingFileId: manifestFileId);

    await _local.clearChangesUpTo(pending.maxSeq);
    await _local.setBackupPosition(generation: updated.generation, appliedDeltas: index + 1);
    final uploaded = bytes.length + manifestBytes;
    await _local.recordSuccess(at: now, uploadedBytes: uploaded, totalBytes: updated.totalBytes);
    return BackupUploaded(uploadedBytes: uploaded, wasFullSnapshot: false);
  }

  Future<BackupOutcome> _uploadSnapshot(
    DateTime now,
    PendingChanges pending, {
    required String? previousManifestId,
  }) async {
    final generation = _newGeneration();
    final raw = File(p.join((await _tempDirectory()).path, 'backup_$generation.sqlite'));
    late final List<int> bytes;
    try {
      await _local.writeSnapshot(raw);
      final contents = await raw.readAsBytes();
      // Compressing a few MB would stall the UI thread; do it off-isolate.
      bytes = await Isolate.run(() => gzip.encode(contents));
    } finally {
      if (await raw.exists()) await raw.delete();
    }

    final name = 'snapshot_$generation.sqlite.gz';
    final fileId = await _remote.upload(name, bytes);
    final manifest = BackupManifest(
      format: BackupManifest.currentFormat,
      schemaVersion: _schemaVersion,
      generation: generation,
      snapshot: BackupFileRef(fileId: fileId, name: name, sizeBytes: bytes.length, createdAt: now),
      deltas: const [],
      updatedAt: now,
    );
    final manifestBytes = await _writeManifest(manifest, existingFileId: previousManifestId);

    await _local.clearChangesUpTo(pending.maxSeq);
    await _local.setBackupPosition(generation: generation, appliedDeltas: 0);
    final uploaded = bytes.length + manifestBytes;
    await _local.recordSuccess(at: now, uploadedBytes: uploaded, totalBytes: manifest.totalBytes);

    // The new snapshot is committed; the old chain (and the pre-incremental
    // whole-file backup) is now garbage. Failing to delete it only wastes
    // Drive space until the next snapshot retries.
    try {
      await _deleteUnreferenced(manifest);
    } catch (_) {}

    return BackupUploaded(uploadedBytes: uploaded, wasFullSnapshot: true);
  }

  Future<int> _writeManifest(BackupManifest manifest, {String? existingFileId}) async {
    await _remote.writeManifest(manifest, existingFileId: existingFileId);
    return utf8.encode(jsonEncode(manifest.toJson())).length;
  }

  Future<void> _deleteUnreferenced(BackupManifest manifest) async {
    final keep = {manifest.snapshot.fileId, ...manifest.deltas.map((d) => d.fileId)};
    for (final file in await _remote.listFiles()) {
      final ours = file.name.startsWith('snapshot_') ||
          file.name.startsWith('delta_') ||
          file.name == legacyFileName;
      if (ours && !keep.contains(file.id)) await _remote.delete(file.id);
    }
  }

  String _newGeneration() {
    final random = Random.secure();
    final suffix = List.generate(6, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return '${_now().toUtc().millisecondsSinceEpoch}$suffix';
  }

  // ---------------------------------------------------------------------------
  // Restore
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<RestoreOutcome> restore() async {
    try {
      final remote = await _remote.readManifest();
      if (remote == null) return Success(await _restoreLegacy());
      final manifest = remote.manifest;

      if (manifest.format > BackupManifest.currentFormat || manifest.schemaVersion > _schemaVersion) {
        return Error(DriveFailure(
          'This backup was made by a newer version of the app. Update the app to restore it.',
        ));
      }

      final localGeneration = await _local.getGeneration();
      final applied = await _local.getAppliedDeltas();
      if (localGeneration == manifest.generation && applied <= manifest.deltas.length) {
        return Success(await _catchUpInPlace(manifest, applied));
      }
      return Success(await _restoreFull(manifest));
    } catch (e) {
      return Error(DriveFailure('Restore failed: $e'));
    }
  }

  /// This database already contains the snapshot and the first [applied]
  /// deltas: fetch only the rest.
  Future<RestoreOutcome> _catchUpInPlace(BackupManifest manifest, int applied) async {
    var downloaded = 0;
    for (final ref in manifest.deltas.skip(applied)) {
      final bytes = await _remote.download(ref.fileId);
      downloaded += bytes.length;
      await _local.applyChanges(_decodeDelta(bytes).changes);
    }
    await _local.setBackupPosition(
      generation: manifest.generation,
      appliedDeltas: manifest.deltas.length,
    );
    return RestoreAppliedInPlace(
      appliedDeltas: manifest.deltas.length - applied,
      downloadedBytes: downloaded,
    );
  }

  /// Rebuild the database from the snapshot plus every delta, in a staging
  /// file next to the live one. The live database is untouched until the
  /// caller swaps the finished file in, so a failed download loses nothing.
  Future<RestoreOutcome> _restoreFull(BackupManifest manifest) async {
    final snapshot = await _remote.download(manifest.snapshot.fileId);
    var downloaded = snapshot.length;
    final staging = await _freshStagingFile();
    await staging.writeAsBytes(await Isolate.run(() => gzip.decode(snapshot)), flush: true);

    final accountEmail = await _local.getAccountEmail();
    // Opening runs drift's migrations, so an older snapshot is brought up to
    // the current schema before any delta is applied to it.
    final db = _openDatabase(staging);
    try {
      final staged = BackupLocalDataSource(db);
      for (final ref in manifest.deltas) {
        final bytes = await _remote.download(ref.fileId);
        downloaded += bytes.length;
        await staged.applyChanges(_decodeDelta(bytes).changes);
      }
      await staged.resetTrackingAfterRestore();
      await staged.setBackupPosition(
        generation: manifest.generation,
        appliedDeltas: manifest.deltas.length,
      );
      await staged.recordSuccess(
        at: manifest.updatedAt,
        uploadedBytes: 0,
        totalBytes: manifest.totalBytes,
      );
      if (accountEmail != null) await staged.setAccountEmail(accountEmail);
    } finally {
      await db.close();
    }
    return RestoreNeedsReload(stagedFilePath: staging.path, downloadedBytes: downloaded);
  }

  /// Backups made before incremental backup were one uncompressed file.
  Future<RestoreOutcome> _restoreLegacy() async {
    final legacy = (await _remote.listFiles()).where((f) => f.name == legacyFileName);
    if (legacy.isEmpty) return RestoreNoBackup();

    final bytes = await _remote.download(legacy.first.id);
    final staging = await _freshStagingFile();
    await staging.writeAsBytes(bytes, flush: true);

    final accountEmail = await _local.getAccountEmail();
    final db = _openDatabase(staging);
    try {
      final staged = BackupLocalDataSource(db);
      await staged.resetTrackingAfterRestore();
      // No generation: the next backup takes the first incremental snapshot
      // and deletes this legacy file.
      await staged.setBackupPosition(generation: null, appliedDeltas: 0);
      if (accountEmail != null) await staged.setAccountEmail(accountEmail);
    } finally {
      await db.close();
    }
    return RestoreNeedsReload(stagedFilePath: staging.path, downloadedBytes: bytes.length);
  }

  Future<File> _freshStagingFile() async {
    final staging = await _restoreStagingFile();
    for (final suffix in const ['', '-journal', '-wal', '-shm']) {
      final f = File('${staging.path}$suffix');
      if (await f.exists()) await f.delete();
    }
    return staging;
  }

  BackupDelta _decodeDelta(List<int> bytes) =>
      BackupDelta.fromJson(jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>);

  // ---------------------------------------------------------------------------
  // Account deletion
  // ---------------------------------------------------------------------------

  @override
  ResultVoid deleteRemoteBackup() => _guard(() async {
        await _scheduler.cancel();
        for (final file in await _remote.listFiles()) {
          await _remote.delete(file.id);
        }
        await _local.setBackupPosition(generation: null, appliedDeltas: 0);
      }, DriveFailure.new);

  ResultFuture<T> _guard<T>(Future<T> Function() body, Failure Function(String) failure) async {
    try {
      return Success(await body());
    } catch (e) {
      return Error(failure(e.toString()));
    }
  }
}
