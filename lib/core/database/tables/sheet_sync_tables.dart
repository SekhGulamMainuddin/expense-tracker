import 'package:drift/drift.dart';

/// Expenses changed in the app since they were last written to the linked
/// Google Sheet. Filled by SQLite triggers, and only while a sheet is linked
/// (see `AppDatabase.sheetTriggerStatements`).
class SheetChanges extends Table {
  IntColumn get seq => integer().autoIncrement()();

  IntColumn get expenseId => integer().unique()();
}

/// Which sheet row an expense is, and what that row held when both sides
/// last agreed. Comparing each side with [fingerprint] tells which side
/// changed since.
class SheetLinks extends Table {
  IntColumn get expenseId => integer()();

  TextColumn get tabTitle => text()();

  TextColumn get fingerprint => text()();

  /// False until the row's hidden tag is known to be written to the sheet.
  BoolColumn get confirmed => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {expenseId};
}

/// The category a sheet description maps to, chosen during the import, so
/// rows typed into the sheet later are filed the same way.
class CategoryRules extends Table {
  /// Normalized description: lower-case, single-spaced.
  TextColumn get pattern => text()();

  IntColumn get categoryId => integer()();

  @override
  Set<Column> get primaryKey => {pattern};
}

/// A change that lost because the same expense changed on both sides
/// between two syncs. Kept so nothing is silently thrown away.
class SheetConflicts extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get expenseId => integer()();

  /// What the sheet had, as "date|description|amount", or empty if the row
  /// was deleted in the sheet.
  TextColumn get sheetVersion => text()();

  /// What the app kept, in the same form, or empty if deleted in the app.
  TextColumn get appVersion => text()();

  DateTimeColumn get createdAt => dateTime()();
}
