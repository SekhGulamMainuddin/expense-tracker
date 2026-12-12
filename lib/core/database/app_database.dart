import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:meta/meta.dart';
import 'package:expense_tracker/core/database/tables/expense_table.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/core/database/tables/key_value_store_table.dart';
import 'package:expense_tracker/core/database/tables/custom_icons_table.dart';
import 'package:expense_tracker/core/database/tables/sync_changes_table.dart';
import 'package:expense_tracker/core/database/tables/sheet_sync_tables.dart';
import 'package:expense_tracker/core/database/tables/interest_quarters_table.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'dao/expense_dao.dart';
import 'dao/key_value_store_dao.dart';
import 'dao/custom_icon_dao.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Expenses,
    Categories,
    KeyValueStore,
    CustomIcons,
    SyncChanges,
    SheetChanges,
    SheetLinks,
    CategoryRules,
    SheetConflicts,
    InterestQuarters,
  ],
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
  int get schemaVersion => 7;

  /// Tables whose rows are copied into incremental backups, mapped to their
  /// primary-key column. `sync_changes` itself is deliberately absent.
  static const Map<String, String> backupTables = {
    'categories': 'id',
    'expenses': 'id',
    'custom_icons': 'id',
    'key_value_store': 'key',
    'sheet_links': 'expense_id',
    'category_rules': 'pattern',
    'interest_quarters': 'key',
  };

  /// Primary keys stored as integers, which must be bound as integers.
  static const Set<String> integerKeys = {'id', 'expense_id'};

  /// Key/value rows that never travel in an incremental backup: the exchange
  /// rate cache (re-fetched every 12h, so it would churn a delta daily), the
  /// backup bookkeeping itself (writing it must not create a change) and
  /// other per-device state such as when the sheet last synced.
  static const String backupStateKeyPrefix = 'backup.';
  static const String deviceStateKeyPrefix = 'device.';
  static const String exchangeRatesKey = 'exchangeRates';

  /// Set while a Google Sheet is linked; the sheet triggers check for it.
  static const String sheetIdKey = 'sheet.spreadsheetId';

  /// SQLite triggers that record every insert, update and delete on the
  /// [backupTables] into `sync_changes`.
  static List<String> get syncTriggerStatements {
    final statements = <String>[];
    for (final MapEntry(key: table, value: pk) in backupTables.entries) {
      final filter = table == 'key_value_store'
          ? " WHEN {row}.key NOT LIKE '$backupStateKeyPrefix%' "
              "AND {row}.key NOT LIKE '$deviceStateKeyPrefix%' "
              "AND {row}.key <> '$exchangeRatesKey'"
          : '';
      // Delete-then-insert rather than INSERT OR REPLACE: when the statement
      // that fired the trigger has its own conflict clause (an upsert), SQLite
      // applies that clause inside the trigger too, and the trigger's insert
      // would then fail on the unique key instead of replacing.
      String record(String row) =>
          "DELETE FROM sync_changes WHERE table_name = '$table' AND row_key = CAST($row.$pk AS TEXT); "
          "INSERT INTO sync_changes (table_name, row_key) "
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

  /// Queue every expense change for the linked sheet, but only while one is
  /// linked, so nothing piles up (or gets pushed later) before that.
  static List<String> get sheetTriggerStatements {
    const linked = "EXISTS (SELECT 1 FROM key_value_store WHERE key = '$sheetIdKey')";
    String record(String row) =>
        'DELETE FROM sheet_changes WHERE expense_id = $row.id; '
        'INSERT INTO sheet_changes (expense_id) VALUES ($row.id);';
    return [
      'CREATE TRIGGER IF NOT EXISTS trg_sheet_expenses_insert AFTER INSERT ON expenses '
          'WHEN $linked BEGIN ${record('NEW')} END',
      'CREATE TRIGGER IF NOT EXISTS trg_sheet_expenses_update AFTER UPDATE ON expenses '
          'WHEN $linked BEGIN ${record('OLD')} ${record('NEW')} END',
      'CREATE TRIGGER IF NOT EXISTS trg_sheet_expenses_delete AFTER DELETE ON expenses '
          'WHEN $linked BEGIN ${record('OLD')} END',
    ];
  }

  Future<void> _createSyncTriggers() async {
    for (final statement in [...syncTriggerStatements, ...sheetTriggerStatements]) {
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
          // Triggers are created once every table exists, after all steps.
        }
        if (from < 6) {
          await m.createTable(sheetChanges);
          await m.createTable(sheetLinks);
          await m.createTable(categoryRules);
          await m.createTable(sheetConflicts);
          // Every version-5 trigger is replaced: the key/value ones gained the
          // device-state exclusion, and all now delete-then-insert.
          for (final table in const ['categories', 'expenses', 'custom_icons', 'key_value_store']) {
            for (final op in const ['insert', 'update', 'delete']) {
              await customStatement('DROP TRIGGER IF EXISTS trg_sync_${table}_$op');
            }
          }
        }
        if (from < 7) {
          await m.createTable(interestQuarters);
        }
        // Once every table exists: creates whichever triggers are missing.
        await _createSyncTriggers();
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
