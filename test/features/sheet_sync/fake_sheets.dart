import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';

import 'sheet_fixture.dart';

/// Google Sheets in memory: the user's spreadsheet ([book]) plus any the
/// app creates. Batches are atomic, as in the real API.
class FakeSheets implements SheetsGateway {
  FakeSheets(List<GridTab> tabs) : book = GridWorkbook(tabs);

  /// The user's own spreadsheet (any id that was not created here).
  final GridWorkbook book;

  /// Spreadsheets created by [copyToNewSpreadsheet], by id.
  final Map<String, GridWorkbook> created = {};
  final Map<String, String> titles = {};
  int tabReads = 0;
  int batches = 0;

  /// Batches sent to the user's own spreadsheet: should stay 0 after the
  /// app sheet exists (except removing the old tags).
  int originalBatches = 0;
  bool failNextApply = false;
  int _nextSheetId = 500;

  GridWorkbook _book(String spreadsheetId) => created[spreadsheetId] ?? book;

  /// The newest spreadsheet the app made.
  GridWorkbook? get appBook => created.isEmpty ? null : created.values.last;

  /// A tab of the synced sheet: the app's copy once it exists.
  GridTab tab(String title) => (appBook ?? book).byTitle(title)!;

  GridTab appTab(String title) => appBook!.byTitle(title)!;

  /// A tab of the user's own spreadsheet.
  GridTab originalTab(String title) => book.byTitle(title)!;

  @override
  Future<SpreadsheetInfo> getInfo(String spreadsheetId) async =>
      SpreadsheetInfo(title: titles[spreadsheetId] ?? 'Expenditure', tabs: [
        for (final t in _book(spreadsheetId).tabs.values)
          SheetTabInfo(sheetId: t.sheetId, title: t.title, index: t.index, rowCount: t.rows.length),
      ]);

  @override
  Future<GridTab> readTab(String spreadsheetId, SheetTabInfo info) async {
    tabReads++;
    return _book(spreadsheetId).tabs[info.sheetId]!.copy();
  }

  @override
  Future<Map<int, String>> readMonthColors(String spreadsheetId) async => monthColors;

  @override
  Future<void> apply(String spreadsheetId, List<SheetEdit> edits) async {
    if (failNextApply) {
      failNextApply = false;
      throw Exception('network dropped');
    }
    final target = _book(spreadsheetId);
    // All or nothing: apply to copies, then swap in.
    final trial = GridWorkbook([for (final t in target.tabs.values) t.copy()]);
    trial.apply(edits);
    target.tabs
      ..clear()
      ..addAll(trial.tabs);
    batches++;
    if (!created.containsKey(spreadsheetId)) originalBatches++;
  }

  @override
  Future<int?> findTaggedSheetId(String spreadsheetId, String expenseId) async {
    for (final t in _book(spreadsheetId).tabs.values) {
      if (t.rowTags.containsValue(expenseId)) return t.sheetId;
    }
    return null;
  }

  @override
  Future<String> copyToNewSpreadsheet({
    required String fromSpreadsheetId,
    required List<SheetTabInfo> tabs,
    required String title,
  }) async {
    final source = _book(fromSpreadsheetId);
    final id = 'app-sheet-${created.length + 1}';
    var index = 0;
    created[id] = GridWorkbook([
      for (final info in [...tabs]..sort((a, b) => a.index.compareTo(b.index)))
        // A copy: same values, formatting and title; a new sheet id; and,
        // like Google's copyTo, the row metadata comes along.
        source.tabs[info.sheetId]!.copy().copy(sheetId: _nextSheetId++, index: index++),
    ]);
    titles[id] = title;
    return id;
  }
}
