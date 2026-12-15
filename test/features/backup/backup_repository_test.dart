import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_local_data_source.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_remote_data_source.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_scheduler.dart';
import 'package:expense_tracker/features/backup/data/models/backup_manifest.dart';
import 'package:expense_tracker/features/backup/data/repositories/backup_repository_impl.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_frequency.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';
import 'package:flutter_test/flutter_test.dart';

/// Drive's app folder, in memory. Counts bytes moved in each direction so
/// tests can assert on data usage, which is the point of the feature.
class FakeDrive implements BackupRemoteDataSource {
  final files = <String, ({String name, List<int> bytes})>{};
  var _nextId = 0;
  var uploadedBytes = 0;
  var downloadedBytes = 0;

  /// Fail the next upload whose name starts with this prefix.
  String? failUploadOf;

  String _put(String name, List<int> bytes) {
    final id = 'f${_nextId++}';
    files[id] = (name: name, bytes: List.of(bytes));
    return id;
  }

  @override
  Future<({BackupManifest manifest, String fileId})?> readManifest() async {
    for (final MapEntry(key: id, value: f) in files.entries) {
      if (f.name == BackupManifest.fileName) {
        downloadedBytes += f.bytes.length;
        final json = jsonDecode(utf8.decode(f.bytes)) as Map<String, dynamic>;
        return (manifest: BackupManifest.fromJson(json), fileId: id);
      }
    }
    return null;
  }

  @override
  Future<void> writeManifest(BackupManifest manifest, {String? existingFileId}) async {
    final bytes = utf8.encode(jsonEncode(manifest.toJson()));
    uploadedBytes += bytes.length;
    if (existingFileId != null) {
      files[existingFileId] = (name: BackupManifest.fileName, bytes: bytes);
    } else {
      _put(BackupManifest.fileName, bytes);
    }
  }

  @override
  Future<String> upload(String name, List<int> bytes) async {
    if (failUploadOf != null && name.startsWith(failUploadOf!)) {
      failUploadOf = null;
      throw const SocketException('connection dropped');
    }
    uploadedBytes += bytes.length;
    return _put(name, bytes);
  }

  @override
  Future<List<int>> download(String fileId) async {
    final bytes = files[fileId]!.bytes;
    downloadedBytes += bytes.length;
    return bytes;
  }

  @override
  Future<void> delete(String fileId) async => files.remove(fileId);

  @override
  Future<List<RemoteFile>> listFiles() async =>
      [for (final e in files.entries) (id: e.key, name: e.value.name)];

  Iterable<String> get names => files.values.map((f) => f.name);

  void resetCounters() {
    uploadedBytes = 0;
    downloadedBytes = 0;
  }
}

class FakeScheduler implements BackupScheduler {
  var scheduled = false;

  @override
  Future<void> schedule() async => scheduled = true;

  @override
  Future<void> cancel() async => scheduled = false;
}

/// One phone: its database plus the repository wired to the shared drive.
class Device {
  Device(this.db, FakeDrive drive, this.dir, {required DateTime Function() clock, Future<bool> Function()? mayWrite})
      : local = BackupLocalDataSource(db),
        scheduler = FakeScheduler() {
    repo = BackupRepositoryImpl(
      local: local,
      remote: drive,
      scheduler: scheduler,
      schemaVersion: db.schemaVersion,
      tempDirectory: () async => dir,
      restoreStagingFile: () async => File('${dir.path}/staged_${identityHashCode(this)}.sqlite'),
      openDatabase: AppDatabase.fromFile,
      mayWrite: mayWrite,
      clock: clock,
    );
  }

  final AppDatabase db;
  final Directory dir;
  final BackupLocalDataSource local;
  final FakeScheduler scheduler;
  late final BackupRepositoryImpl repo;

  late int foodId;

  Future<void> seedCategory() async {
    foodId = await db.expenseDao.createCategory(title: 'Food', icon: 'restaurant', color: 0xFFFF5722);
  }

  Future<int> addExpense(double amount, {String? title}) => db.expenseDao.addExpense(
        amount: amount,
        baseAmount: amount,
        title: title,
        categoryId: foodId,
        currency: Currency.inr,
        date: DateTime(2026, 12, 1),
      );

  Future<List<String?>> titles() async {
    final rows = await db.customSelect('SELECT title FROM expenses ORDER BY id').get();
    return [for (final r in rows) r.data['title'] as String?];
  }
}

void main() {
  late Directory dir;
  late FakeDrive drive;
  late DateTime now;
  final opened = <AppDatabase>[];

  Device newDevice({AppDatabase? db, Future<bool> Function()? mayWrite}) {
    final database = db ?? AppDatabase.forTesting(NativeDatabase.memory());
    opened.add(database);
    return Device(database, drive, dir, clock: () => now, mayWrite: mayWrite);
  }

  /// What the app does with a [RestoreNeedsReload]: open the staged file as
  /// the phone's new live database.
  Device adoptRestored(RestoreOutcome outcome) {
    expect(outcome, isA<RestoreNeedsReload>());
    final path = (outcome as RestoreNeedsReload).stagedFilePath;
    final live = File('${dir.path}/live_${opened.length}.sqlite');
    File(path).renameSync(live.path);
    return newDevice(db: AppDatabase.fromFile(live));
  }

  T ok<T>(dynamic result) {
    expect(result.failureOrNull?.message, isNull);
    return result.dataOrNull as T;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('backup_test');
    drive = FakeDrive();
    now = DateTime(2026, 12, 12, 9);
  });

  tearDown(() async {
    for (final db in opened) {
      await db.close();
    }
    opened.clear();
    await dir.delete(recursive: true);
  });

  group('change tracking', () {
    test('records inserts, updates and deletes, one entry per row', () async {
      final phone = newDevice();
      await phone.seedCategory();
      final id = await phone.addExpense(10);
      await phone.db.expenseDao.updateExpenseValues(
        id: id, amount: 20, baseAmount: 20, categoryId: phone.foodId);
      final gone = await phone.addExpense(30);
      await phone.db.expenseDao.deleteExpense(gone);

      final pending = await phone.local.readPendingChanges();
      expect(pending.rows, unorderedEquals([
        (table: 'categories', key: '${phone.foodId}'),
        (table: 'expenses', key: '$id'),
        (table: 'expenses', key: '$gone'),
      ]));
    });

    test('ignores the rate cache and backup bookkeeping, tracks settings', () async {
      final phone = newDevice();
      await phone.db.keyValueStoreDao.setValue(AppDatabase.exchangeRatesKey, {'usd': 1});
      await phone.local.setFrequency(BackupFrequency.weekly);
      await phone.db.keyValueStoreDao.setValue('monthlyLimit', 2000.0);

      final pending = await phone.local.readPendingChanges();
      expect(pending.rows, [(table: 'key_value_store', key: 'monthlyLimit')]);
    });
  });

  group('backup', () {
    test('first backup uploads a compressed snapshot and clears pending', () async {
      final phone = newDevice();
      await phone.seedCategory();
      await phone.addExpense(10);

      final outcome = ok<BackupOutcome>(await phone.repo.backUpNow());

      expect(outcome, isA<BackupUploaded>().having((o) => o.wasFullSnapshot, 'snapshot', true));
      expect(drive.names, containsAll([BackupManifest.fileName]));
      expect(drive.names.where((n) => n.startsWith('snapshot_')), hasLength(1));
      expect(await phone.local.countPendingChanges(), 0);
    });

    test('a phone another phone has replaced uploads nothing, even on "Back up now"', () async {
      final phone = newDevice(mayWrite: () async => false);
      await phone.seedCategory();
      await phone.addExpense(10);

      final outcome = ok<BackupOutcome>(await phone.repo.backUpNow());

      expect(outcome, isA<BackupSkipped>());
      expect(drive.names, isEmpty);
      expect(await phone.local.countPendingChanges(), greaterThan(0));
    });

    test('a later backup uploads only the changed rows, far less than a snapshot', () async {
      final phone = newDevice();
      await phone.seedCategory();
      for (var i = 0; i < 500; i++) {
        await phone.addExpense(i.toDouble(), title: 'Expense number $i');
      }
      ok<BackupOutcome>(await phone.repo.backUpNow());
      final snapshotSize = (await drive.readManifest())!.manifest.snapshot.sizeBytes;

      await phone.addExpense(42, title: 'Lunch');
      drive.resetCounters();
      final outcome = ok<BackupOutcome>(await phone.repo.backUpNow()) as BackupUploaded;

      expect(outcome.wasFullSnapshot, isFalse);
      expect(drive.names.where((n) => n.startsWith('delta_')), hasLength(1));
      // Delta + manifest, compared with the snapshot of 500 rows.
      expect(drive.uploadedBytes, lessThan(snapshotSize ~/ 4));
      expect(outcome.uploadedBytes, drive.uploadedBytes);
    });

    test('nothing changed: uploads nothing and still counts as a backup', () async {
      final phone = newDevice();
      await phone.seedCategory();
      ok<BackupOutcome>(await phone.repo.backUpNow());
      final filesBefore = drive.files.length;
      drive.resetCounters();
      now = now.add(const Duration(days: 1));

      final outcome = ok<BackupOutcome>(await phone.repo.backUpNow()) as BackupUploaded;

      expect(outcome.uploadedBytes, 0);
      expect(drive.uploadedBytes, 0);
      expect(drive.files.length, filesBefore);
      expect((ok<BackupStatus>(await phone.repo.getStatus())).lastSuccessAt, now);
    });

    test('a failed upload keeps the changes pending and the old backup intact', () async {
      final phone = newDevice();
      await phone.seedCategory();
      ok<BackupOutcome>(await phone.repo.backUpNow());
      final manifestBefore = jsonEncode((await drive.readManifest())!.manifest.toJson());

      await phone.addExpense(5);
      drive.failUploadOf = 'delta_';
      final result = await phone.repo.backUpNow();

      expect(result.isFailure, isTrue);
      expect(await phone.local.countPendingChanges(), 1);
      expect(jsonEncode((await drive.readManifest())!.manifest.toJson()), manifestBefore);
      // The lock was released, so the retry goes through.
      expect(ok<BackupOutcome>(await phone.repo.backUpNow()), isA<BackupUploaded>());
      expect(await phone.local.countPendingChanges(), 0);
    });

    test('compacts into a fresh snapshot once deltas pile up, deleting the old chain', () async {
      final phone = newDevice();
      await phone.seedCategory();
      // A large snapshot, so the size ratio does not trigger before the count.
      for (var i = 0; i < 2000; i++) {
        await phone.addExpense(i.toDouble(), title: 'Seed $i');
      }
      ok<BackupOutcome>(await phone.repo.backUpNow());
      final firstGeneration = (await drive.readManifest())!.manifest.generation;

      for (var i = 0; i < BackupRepositoryImpl.maxDeltas; i++) {
        await phone.addExpense(1);
        ok<BackupOutcome>(await phone.repo.backUpNow());
      }
      expect((await drive.readManifest())!.manifest.deltas, hasLength(BackupRepositoryImpl.maxDeltas));

      await phone.addExpense(2);
      final outcome = ok<BackupOutcome>(await phone.repo.backUpNow()) as BackupUploaded;

      final manifest = (await drive.readManifest())!.manifest;
      expect(outcome.wasFullSnapshot, isTrue);
      expect(manifest.generation, isNot(firstGeneration));
      expect(manifest.deltas, isEmpty);
      expect(drive.names.where((n) => n.startsWith('delta_')), isEmpty);
      expect(drive.names.where((n) => n.startsWith('snapshot_')), hasLength(1));
    });

    test('a second run while one holds the lock is skipped', () async {
      final phone = newDevice();
      await phone.seedCategory();
      expect(await phone.local.tryAcquireLock(now), isTrue);

      expect(ok<BackupOutcome>(await phone.repo.backUpNow()), isA<BackupSkipped>());
      expect(drive.files, isEmpty);
    });

    test('an abandoned lock expires', () async {
      final phone = newDevice();
      await phone.seedCategory();
      await phone.local.tryAcquireLock(now);
      now = now.add(BackupLocalDataSource.lockTtl + const Duration(minutes: 1));

      expect(ok<BackupOutcome>(await phone.repo.backUpNow()), isA<BackupUploaded>());
    });
  });

  group('schedule', () {
    test('skips when signed out, then runs once due, then waits for the next period', () async {
      final phone = newDevice();
      await phone.seedCategory();
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupSkipped>());

      ok<void>(await phone.repo.enableAutoBackup(accountEmail: 'me@example.com'));
      expect(phone.scheduler.scheduled, isTrue);
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupUploaded>());

      now = now.add(const Duration(hours: 12));
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupSkipped>());

      now = now.add(const Duration(hours: 12));
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupUploaded>());
    });

    test('manual frequency never backs up on its own and cancels the job', () async {
      final phone = newDevice();
      ok<void>(await phone.repo.enableAutoBackup(accountEmail: 'me@example.com'));
      ok<void>(await phone.repo.setFrequency(BackupFrequency.manual));

      expect(phone.scheduler.scheduled, isFalse);
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupSkipped>());
    });

    test('sign-out stops automatic backups', () async {
      final phone = newDevice();
      ok<void>(await phone.repo.enableAutoBackup(accountEmail: 'me@example.com'));
      ok<void>(await phone.repo.disableAutoBackup());

      expect(phone.scheduler.scheduled, isFalse);
      expect(ok<BackupOutcome>(await phone.repo.backUpIfDue()), isA<BackupSkipped>());
    });
  });

  group('restore', () {
    test('a new phone rebuilds snapshot + deltas, including edits and deletes', () async {
      final old = newDevice();
      await old.seedCategory();
      final keep = await old.addExpense(10, title: 'Rent');
      final drop = await old.addExpense(20, title: 'Mistake');
      await old.db.keyValueStoreDao.setValue('monthlyLimit', 2500.0);
      ok<BackupOutcome>(await old.repo.backUpNow());

      await old.db.expenseDao.updateExpenseValues(
        id: keep, amount: 11, baseAmount: 11, title: 'Rent (fixed)', categoryId: old.foodId);
      await old.db.expenseDao.deleteExpense(drop);
      await old.addExpense(30, title: 'Coffee');
      ok<BackupOutcome>(await old.repo.backUpNow());

      final fresh = newDevice();
      ok<void>(await fresh.repo.enableAutoBackup(accountEmail: 'me@example.com'));
      final restored = adoptRestored(ok<RestoreOutcome>(await fresh.repo.restore()));

      expect(await restored.titles(), ['Rent (fixed)', 'Coffee']);
      expect(await restored.db.keyValueStoreDao.getValue<double>('monthlyLimit'), 2500.0);
      // Data that came from Drive is not "pending" and must not go back up.
      expect(await restored.local.countPendingChanges(), 0);
      expect(await restored.local.getAccountEmail(), 'me@example.com');
      // The restored phone continues the same chain with a small delta.
      await restored.seedCategory();
      final next = ok<BackupOutcome>(await restored.repo.backUpNow()) as BackupUploaded;
      expect(next.wasFullSnapshot, isFalse);
    });

    test('an up-to-date phone downloads only the deltas it is missing', () async {
      final phone = newDevice();
      await phone.seedCategory();
      await phone.addExpense(10, title: 'Rent');
      ok<BackupOutcome>(await phone.repo.backUpNow());

      // Same phone after reinstall-free re-login: nothing new on Drive.
      drive.resetCounters();
      final nothing = ok<RestoreOutcome>(await phone.repo.restore());
      expect(nothing, isA<RestoreAppliedInPlace>().having((o) => o.appliedDeltas, 'deltas', 0));
      final manifestOnly = drive.downloadedBytes;
      expect(manifestOnly, lessThan(1024));

      // A second phone restored from this backup, then the first one moves on.
      final second = adoptRestored(ok<RestoreOutcome>(await newDevice().repo.restore()));
      await phone.addExpense(20, title: 'Taxi');
      ok<BackupOutcome>(await phone.repo.backUpNow());

      drive.resetCounters();
      final caughtUp = ok<RestoreOutcome>(await second.repo.restore());

      expect(caughtUp, isA<RestoreAppliedInPlace>().having((o) => o.appliedDeltas, 'deltas', 1));
      expect(await second.titles(), ['Rent', 'Taxi']);
      expect(await second.local.countPendingChanges(), 0);
      final snapshotSize = (await drive.readManifest())!.manifest.snapshot.sizeBytes;
      expect(drive.downloadedBytes, lessThan(snapshotSize + 1024));
    });

    test('no backup on Drive', () async {
      expect(ok<RestoreOutcome>(await newDevice().repo.restore()), isA<RestoreNoBackup>());
    });

    test('refuses a backup from a newer schema', () async {
      final phone = newDevice();
      await phone.seedCategory();
      ok<BackupOutcome>(await phone.repo.backUpNow());
      final found = (await drive.readManifest())!;
      final m = found.manifest;
      await drive.writeManifest(
        BackupManifest(
          format: m.format,
          schemaVersion: m.schemaVersion + 1,
          generation: m.generation,
          snapshot: m.snapshot,
          deltas: m.deltas,
          updatedAt: m.updatedAt,
        ),
        existingFileId: found.fileId,
      );

      final result = await newDevice().repo.restore();
      expect(result.failureOrNull?.message, contains('newer version'));
    });

    test('restores a pre-incremental whole-file backup, then replaces it', () async {
      // Build a legacy backup: the raw database file of an older install.
      final legacyDb = File('${dir.path}/legacy.sqlite');
      final old = newDevice(db: AppDatabase.fromFile(legacyDb));
      await old.seedCategory();
      await old.addExpense(10, title: 'From the old app');
      await old.db.close();
      opened.remove(old.db);
      drive.files['legacy'] = (name: AppDatabase.dbFileName, bytes: legacyDb.readAsBytesSync());

      final restored = adoptRestored(ok<RestoreOutcome>(await newDevice().repo.restore()));
      expect(await restored.titles(), ['From the old app']);

      final outcome = ok<BackupOutcome>(await restored.repo.backUpNow()) as BackupUploaded;
      expect(outcome.wasFullSnapshot, isTrue);
      expect(drive.names, isNot(contains(AppDatabase.dbFileName)));
    });
  });

  test('upgrading a v4 database adds tracking without touching existing rows', () async {
    final file = File('${dir.path}/v4.sqlite');
    final v5 = AppDatabase.fromFile(file);
    final phone = Device(v5, drive, dir, clock: () => now);
    await phone.seedCategory();
    await phone.addExpense(10, title: 'Before upgrade');
    // Turn it back into what a v4 install has on disk.
    for (final table in const ['sync_changes', 'sheet_changes', 'sheet_links', 'category_rules', 'sheet_conflicts', 'interest_quarters']) {
      await v5.customStatement('DROP TABLE $table');
    }
    for (final trigger in await v5.customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'trigger'").get()) {
      await v5.customStatement('DROP TRIGGER ${trigger.data['name']}');
    }
    await v5.customStatement('PRAGMA user_version = 4');
    await v5.close();

    final upgraded = newDevice(db: AppDatabase.fromFile(file));
    upgraded.foodId = phone.foodId;
    expect(await upgraded.titles(), ['Before upgrade']);
    expect(await upgraded.local.countPendingChanges(), 0);
    await upgraded.addExpense(20, title: 'After upgrade');
    expect(await upgraded.local.countPendingChanges(), 1);
    // No generation yet, so the first backup is a full snapshot that
    // includes the rows from before the upgrade.
    final first = ok<BackupOutcome>(await upgraded.repo.backUpNow()) as BackupUploaded;
    expect(first.wasFullSnapshot, isTrue);
  });

  test('deleting the remote backup removes every file', () async {
    final phone = newDevice();
    await phone.seedCategory();
    ok<BackupOutcome>(await phone.repo.backUpNow());
    await phone.addExpense(1);
    ok<BackupOutcome>(await phone.repo.backUpNow());

    ok<void>(await phone.repo.deleteRemoteBackup());

    expect(drive.files, isEmpty);
  });
}
