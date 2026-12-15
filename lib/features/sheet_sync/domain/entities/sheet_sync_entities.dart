/// The linked sheet and how the sync is doing.
class SheetSyncStatus {
  const SheetSyncStatus({
    required this.spreadsheetTitle,
    this.appSheetTitle,
    required this.imported,
    required this.lastSyncAt,
    required this.lastError,
    required this.pendingChanges,
    required this.conflicts,
    required this.skippedRows,
  });

  /// The user's own sheet (only read, at import); `null` when none is linked.
  final String? spreadsheetTitle;

  /// The sheet the app made and keeps in sync; `null` until it exists.
  final String? appSheetTitle;
  final bool imported;
  final DateTime? lastSyncAt;
  final String? lastError;
  final int pendingChanges;
  final int conflicts;

  /// Rows the last sync could not read, as "2026 Expenditure, row 82: …".
  final List<String> skippedRows;

  bool get isLinked => spreadsheetTitle != null;

  bool get hasAppSheet => appSheetTitle != null;
}

/// A description that appears in the sheet, with how often, and the
/// category the app suggests for it.
class DescriptionGroup {
  const DescriptionGroup({
    required this.key,
    required this.example,
    required this.count,
    required this.totalAmount,
    required this.suggestedCategoryId,
  });

  /// Normalized description, the key for category rules.
  final String key;

  /// As typed in the sheet, for display.
  final String example;
  final int count;
  final double totalAmount;
  final int? suggestedCategoryId;
}

class UnreadableRow {
  const UnreadableRow({required this.tab, required this.row, required this.text, required this.reason});

  final String tab;

  /// 1-based, as the sheet shows it.
  final int row;
  final String text;
  final String reason;

  @override
  String toString() => '$tab, row $row: $reason${text.isEmpty ? '' : ' ("$text")'}';
}

class ImportPreview {
  const ImportPreview({
    required this.tabs,
    required this.readableRows,
    required this.alreadyInApp,
    required this.groups,
    required this.unreadable,
    required this.categories,
  });

  final List<String> tabs;
  final int readableRows;

  /// Rows matching an app expense (same day, amount, description), which
  /// are linked rather than imported twice.
  final int alreadyInApp;

  /// Most frequent first.
  final List<DescriptionGroup> groups;
  final List<UnreadableRow> unreadable;
  final List<({int id, String name})> categories;
}

class SyncReport {
  int addedFromSheet = 0;
  int updatedFromSheet = 0;
  int deletedFromSheet = 0;
  int writtenToSheet = 0;
  int deletedInSheet = 0;
  int conflicts = 0;
  final List<String> skipped = [];
  bool ran = true;

  int get changes =>
      addedFromSheet + updatedFromSheet + deletedFromSheet + writtenToSheet + deletedInSheet;
}

class SheetConflictEntry {
  const SheetConflictEntry({
    required this.id,
    required this.expenseId,
    required this.sheetVersion,
    required this.appVersion,
    required this.at,
  });

  final int id;
  final int expenseId;

  /// "date · description · amount", or `null` when that side deleted it.
  final String? sheetVersion;
  final String? appVersion;
  final DateTime at;
}
