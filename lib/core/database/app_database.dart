import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:meta/meta.dart';
import 'package:expense_tracker/core/database/tables/expense_table.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/core/database/tables/key_value_store_table.dart';
import 'package:expense_tracker/core/database/tables/custom_icons_table.dart';
import 'package:expense_tracker/core/database/tables/sync_changes_table.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'dao/expense_dao.dart';
import 'dao/key_value_store_dao.dart';
import 'dao/custom_icon_dao.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [Expenses, Categories, KeyValueStore, CustomIcons, SyncChanges],
  daos: [ExpenseDao, KeyValueStoreDao, CustomIconDao],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  /// Lets tests drive the schema against an in-memory database instead of the
  /// app documents directory.
  @visibleForTesting
  AppDatabase.forTesting(super.executor);

  /// Opens a database at an arbitrary path on the calling isolate. Used to
  /// build a restored copy next to the live file before swapping it in.
  AppDatabase.fromFile(File file) : super(NativeDatabase(file, setup: _setup));

  @override
  int get schemaVersion => 5;

  /// Tables whose rows are copied into incremental backups, mapped to their
  /// primary-key column. `sync_changes` itself is deliberately absent.
  static const Map<String, String> backupTables = {
    'categories': 'id',
    'expenses': 'id',
    'custom_icons': 'id',
    'key_value_store': 'key',
  };

  /// Key/value rows that never travel in an incremental backup: the exchange
  /// rate cache (re-fetched every 12h, so it would churn a delta daily) and
  /// the backup bookkeeping itself (writing it must not create a change).
  static const String backupStateKeyPrefix = 'backup.';
  static const String exchangeRatesKey = 'exchangeRates';

  /// SQLite triggers that record every insert, update and delete on the
  /// [backupTables] into `sync_changes`.
  static List<String> get syncTriggerStatements {
    final statements = <String>[];
    for (final MapEntry(key: table, value: pk) in backupTables.entries) {
      final filter = table == 'key_value_store'
          ? " WHEN {row}.key NOT LIKE '$backupStateKeyPrefix%' "
              "AND {row}.key <> '$exchangeRatesKey'"
          : '';
      String record(String row) =>
          "INSERT OR REPLACE INTO sync_changes (table_name, row_key) "
          "VALUES ('$table', CAST($row.$pk AS TEXT));";

      statements
        ..add('CREATE TRIGGER IF NOT EXISTS trg_sync_${table}_insert '
            'AFTER INSERT ON $table${filter.replaceAll('{row}', 'NEW')} '
            'BEGIN ${record('NEW')} END')
        ..add('CREATE TRIGGER IF NOT EXISTS trg_sync_${table}_update '
            'AFTER UPDATE ON $table${filter.replaceAll('{row}', 'NEW')} '
            'BEGIN ${record('OLD')} ${record('NEW')} END')
        ..add('CREATE TRIGGER IF NOT EXISTS trg_sync_${table}_delete '
            'AFTER DELETE ON $table${filter.replaceAll('{row}', 'OLD')} '
            'BEGIN ${record('OLD')} END');
    }
    return statements;
  }

  Future<void> _createSyncTriggers() async {
    for (final statement in syncTriggerStatements) {
      await customStatement(statement);
    }
  }

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _createSyncTriggers();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await m.createTable(keyValueStore);
        }
        if (from < 3) {
          await m.createIndex(
            Index('idx_expenses_date', 'CREATE INDEX idx_expenses_date ON expenses (date)'),
          );
          await m.createIndex(
            Index('idx_expenses_category', 'CREATE INDEX idx_expenses_category ON expenses (category_id)'),
          );
        }
        if (from < 4) {
          await m.createTable(customIcons);
        }
        if (from < 5) {
          // Rows that existed before tracking began are covered by the full
          // snapshot the first backup on this schema always takes.
          await m.createTable(syncChanges);
          await _createSyncTriggers();
        }
      },
    );
  }

  static const String dbFileName = 'db.sqlite';

  static Future<File> getDatabaseFile() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    return File(p.join(dbFolder.path, dbFileName));
  }

  /// Where a restore assembles the replacement database. Same directory as
  /// the live file, so [replaceDatabaseFile] is a rename, not a copy.
  static Future<File> getRestoreStagingFile() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    return File(p.join(dbFolder.path, '$dbFileName.restore'));
  }

  /// Moves [replacement] over the live database file. Every connection to the
  /// live file must be closed first (see `resetServiceLocator`).
  static Future<void> replaceDatabaseFile(File replacement) async {
    final live = await getDatabaseFile();
    for (final suffix in const ['-journal', '-wal', '-shm']) {
      final sidecar = File('${live.path}$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
    await replacement.rename(live.path);
  }
}

/// Lets the app and the background backup job open the same file at once:
/// a writer waits up to 5s for the other's lock instead of failing at once.
void _setup(dynamic database) {
  database.execute('PRAGMA busy_timeout = 5000;');
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final file = await AppDatabase.getDatabaseFile();

    return NativeDatabase.createInBackground(file, setup: _setup);
  });
}
