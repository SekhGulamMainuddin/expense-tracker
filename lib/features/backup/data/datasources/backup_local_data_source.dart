import 'dart:io';

import 'package:drift/drift.dart';
import 'package:expense_tracker/core/database/app_database.dart';

import '../../domain/entities/backup_frequency.dart';
import '../models/backup_manifest.dart';

/// A row recorded in `sync_changes`.
typedef ChangedRow = ({String table, String key});

/// Rows changed since the last backup, and the highest change sequence seen,
/// so exactly these entries can be cleared once they are safely on Drive.
typedef PendingChanges = ({List<ChangedRow> rows, int maxSeq});

/// Every database operation the backup needs. One instance per database, so
/// a restore can drive a staging copy with the same code as the live file.
class BackupLocalDataSource {
  BackupLocalDataSource(this._db);

  final AppDatabase _db;

  static const _prefix = AppDatabase.backupStateKeyPrefix;
  static const _generationKey = '${_prefix}generation';
  static const _appliedDeltasKey = '${_prefix}appliedDeltas';
  static const _lastSuccessKey = '${_prefix}lastSuccessAt';
  static const _lastUploadKey = '${_prefix}lastUploadBytes';
  static const _totalBytesKey = '${_prefix}totalBytes';
  static const _frequencyKey = '${_prefix}frequency';
  static const _accountEmailKey = '${_prefix}accountEmail';
  static const _lockKey = '${_prefix}lock';

  /// A run that crashed or was killed by the OS never releases its lock;
  /// after this long the lock is treated as abandoned.
  static const Duration lockTtl = Duration(minutes: 10);

  /// Stay well below SQLite's bound-variable limit in `IN (...)` lists.
  static const int _chunkSize = 400;

  // ---------------------------------------------------------------------------
  // Change tracking
  // ---------------------------------------------------------------------------

  Future<PendingChanges> readPendingChanges() async {
    final rows = await _db.select(_db.syncChanges).get();
    var maxSeq = 0;
    final changed = <ChangedRow>[];
    for (final row in rows) {
      if (row.seq > maxSeq) maxSeq = row.seq;
      changed.add((table: row.changedTable, key: row.rowKey));
    }
    return (rows: changed, maxSeq: maxSeq);
  }

  Future<int> countPendingChanges() async {
    final count = _db.syncChanges.seq.count();
    final query = _db.selectOnly(_db.syncChanges)..addColumns([count]);
    return (await query.getSingle()).read(count) ?? 0;
  }

  /// Clears the entries that were just uploaded. Rows changed again while the
  /// upload ran were re-recorded with a higher sequence, so they survive.
  Future<void> clearChangesUpTo(int seq) =>
      (_db.delete(_db.syncChanges)..where((c) => c.seq.isSmallerOrEqualValue(seq))).go();

  /// Current contents of [rows]; a row that no longer exists becomes a
  /// deletion (`row: null`).
  Future<List<BackupRowChange>> readRows(List<ChangedRow> rows) async {
    final byTable = <String, List<String>>{};
    for (final row in rows) {
      if (!AppDatabase.backupTables.containsKey(row.table)) continue;
      byTable.putIfAbsent(row.table, () => []).add(row.key);
    }

    final changes = <BackupRowChange>[];
    for (final MapEntry(key: table, value: keys) in byTable.entries) {
      final pk = AppDatabase.backupTables[table]!;
      final found = <String, Map<String, dynamic>>{};
      for (var i = 0; i < keys.length; i += _chunkSize) {
        final chunk = keys.sublist(i, (i + _chunkSize).clamp(0, keys.length));
        final placeholders = List.filled(chunk.length, '?').join(', ');
        final result = await _db.customSelect(
          'SELECT * FROM "$table" WHERE "$pk" IN ($placeholders)',
          variables: [for (final key in chunk) Variable<Object>(_keyVariable(table, key))],
        ).get();
        for (final r in result) {
          found['${r.data[pk]}'] = Map<String, dynamic>.of(r.data);
        }
      }
      for (final key in keys) {
        changes.add(BackupRowChange(table: table, key: key, row: found[key]));
      }
    }
    return changes;
  }

  /// Writes [changes] into this database in one transaction. The triggers
  /// record each write in `sync_changes`; those entries are removed again,
  /// because data that came from Drive must not be uploaded back to it.
  Future<void> applyChanges(List<BackupRowChange> changes) async {
    if (changes.isEmpty) return;
    final columnsByTable = <String, Set<String>>{};

    await _db.transaction(() async {
      final before = (await readPendingChanges()).maxSeq;
      final sheetBefore = await _maxSheetChangeSeq();

      for (final change in changes) {
        final pk = AppDatabase.backupTables[change.table];
        if (pk == null) continue;
        final row = change.row;

        if (row == null) {
          await _db.customStatement(
            'DELETE FROM "${change.table}" WHERE "$pk" = ?',
            [_keyVariable(change.table, change.key)],
          );
          continue;
        }

        final known = columnsByTable[change.table] ??= await _columnsOf(change.table);
        // Drop columns this schema does not have rather than failing the
        // whole restore; missing columns fall back to their defaults.
        final entries = row.entries.where((e) => known.contains(e.key)).toList();
        if (entries.isEmpty) continue;
        final columns = entries.map((e) => '"${e.key}"').join(', ');
        final placeholders = List.filled(entries.length, '?').join(', ');
        await _db.customStatement(
          'INSERT OR REPLACE INTO "${change.table}" ($columns) VALUES ($placeholders)',
          [for (final e in entries) e.value],
        );
      }

      await (_db.delete(_db.syncChanges)..where((c) => c.seq.isBiggerThanValue(before))).go();
      // The linked sheet already has what Drive had: don't queue it again.
      await (_db.delete(_db.sheetChanges)..where((c) => c.seq.isBiggerThanValue(sheetBefore))).go();
    });
  }

  Future<int> _maxSheetChangeSeq() async {
    final max = _db.sheetChanges.seq.max();
    final query = _db.selectOnly(_db.sheetChanges)..addColumns([max]);
    return (await query.getSingle()).read(max) ?? 0;
  }

  Future<Set<String>> _columnsOf(String table) async {
    final info = await _db.customSelect('PRAGMA table_info("$table")').get();
    return {for (final c in info) c.data['name'] as String};
  }

  /// Integer primary keys must be bound as integers, or `id = '12'` would
  /// compare text to an integer column and match nothing.
  Object _keyVariable(String table, String key) =>
      AppDatabase.integerKeys.contains(AppDatabase.backupTables[table]) ? int.parse(key) : key;

  // ---------------------------------------------------------------------------
  // Snapshot
  // ---------------------------------------------------------------------------

  /// Writes a consistent copy of the whole database to [target], taken inside
  /// SQLite, unlike copying the live file, which can catch a half-written
  /// page.
  Future<void> writeSnapshot(File target) async {
    if (await target.exists()) await target.delete();
    final escaped = target.path.replaceAll("'", "''");
    await _db.customStatement("VACUUM INTO '$escaped'");
  }

  /// After a restore: nothing is pending (the data came from Drive), and a
  /// lock copied in with the snapshot belongs to another run.
  Future<void> resetTrackingAfterRestore() async {
    await _db.delete(_db.syncChanges).go();
    await _db.delete(_db.sheetChanges).go();
    await _db.keyValueStoreDao.deleteKey(_lockKey);
    // A snapshot is a copy of the whole file, so it also carries the other
    // phone's per-device state (its device id, sheet sync times, locks).
    // None of it describes this phone.
    await (_db.delete(_db.keyValueStore)
          ..where((r) => r.key.like('${AppDatabase.deviceStateKeyPrefix}%')))
        .go();
  }

  // ---------------------------------------------------------------------------
  // Bookkeeping (key/value rows the triggers ignore)
  // ---------------------------------------------------------------------------

  Future<String?> getGeneration() => _db.keyValueStoreDao.getValue<String>(_generationKey);

  Future<int> getAppliedDeltas() async =>
      await _db.keyValueStoreDao.getValue<int>(_appliedDeltasKey) ?? 0;

  /// Records which point of the Drive backup this database reflects.
  Future<void> setBackupPosition({required String? generation, required int appliedDeltas}) async {
    if (generation == null) {
      await _db.keyValueStoreDao.deleteKey(_generationKey);
    } else {
      await _db.keyValueStoreDao.setValue(_generationKey, generation);
    }
    await _db.keyValueStoreDao.setValue(_appliedDeltasKey, appliedDeltas);
  }

  Future<DateTime?> getLastSuccessAt() async {
    final millis = await _db.keyValueStoreDao.getValue<int>(_lastSuccessKey);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  Future<int> getLastUploadBytes() async =>
      await _db.keyValueStoreDao.getValue<int>(_lastUploadKey) ?? 0;

  Future<int> getTotalBytes() async =>
      await _db.keyValueStoreDao.getValue<int>(_totalBytesKey) ?? 0;

  Future<void> recordSuccess({
    required DateTime at,
    required int uploadedBytes,
    required int totalBytes,
  }) async {
    await _db.keyValueStoreDao.setValue(_lastSuccessKey, at.millisecondsSinceEpoch);
    await _db.keyValueStoreDao.setValue(_lastUploadKey, uploadedBytes);
    await _db.keyValueStoreDao.setValue(_totalBytesKey, totalBytes);
  }

  Future<BackupFrequency> getFrequency() async =>
      BackupFrequency.fromName(await _db.keyValueStoreDao.getValue<String>(_frequencyKey));

  Future<void> setFrequency(BackupFrequency frequency) =>
      _db.keyValueStoreDao.setValue(_frequencyKey, frequency.name);

  Future<String?> getAccountEmail() => _db.keyValueStoreDao.getValue<String>(_accountEmailKey);

  Future<void> setAccountEmail(String? email) async {
    if (email == null) {
      await _db.keyValueStoreDao.deleteKey(_accountEmailKey);
    } else {
      await _db.keyValueStoreDao.setValue(_accountEmailKey, email);
    }
  }

  // ---------------------------------------------------------------------------
  // Cross-isolate lock
  // ---------------------------------------------------------------------------

  /// The app and the background job are separate isolates with separate
  /// connections to the same file, so the lock lives in the database: the
  /// read-then-write below is one SQLite transaction, and if both race, one
  /// of them gets SQLITE_BUSY and backs off.
  Future<bool> tryAcquireLock(DateTime now) async {
    try {
      return await _db.transaction(() async {
        final heldSince = await _db.keyValueStoreDao.getValue<int>(_lockKey);
        if (heldSince != null &&
            now.millisecondsSinceEpoch - heldSince < lockTtl.inMilliseconds) {
          return false;
        }
        await _db.keyValueStoreDao.setValue(_lockKey, now.millisecondsSinceEpoch);
        return true;
      });
    } catch (_) {
      return false;
    }
  }

  Future<void> releaseLock() => _db.keyValueStoreDao.deleteKey(_lockKey);
}
