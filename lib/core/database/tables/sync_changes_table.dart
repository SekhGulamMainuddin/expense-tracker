import 'package:drift/drift.dart';

/// Rows touched since the last successful Drive backup, filled by SQLite
/// triggers (see `AppDatabase.syncTriggerStatements`), never by Dart code.
///
/// One row per (table, row key): a later change to the same row replaces the
/// earlier entry and takes a new, higher [seq]. Whether the change was an
/// insert, update or delete is decided at upload time by checking whether the
/// row still exists, so the operation itself is not stored.
class SyncChanges extends Table {
  IntColumn get seq => integer().autoIncrement()();

  TextColumn get changedTable => text().named('table_name')();

  /// Primary key of the changed row, as text (`expenses.id` -> "12").
  TextColumn get rowKey => text()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {changedTable, rowKey},
      ];
}
