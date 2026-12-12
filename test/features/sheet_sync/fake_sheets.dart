import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';

import 'sheet_fixture.dart';

/// Google Sheets in memory. Batches are atomic, as in the real API.
class FakeSheets implements SheetsGateway {
  FakeSheets(List<GridTab> tabs) : book = GridWorkbook(tabs);

  final GridWorkbook book;
  int tabReads = 0;
  int batches = 0;
  bool failNextApply = false;

  GridTab tab(String title) => book.byTitle(title)!;

  @override
  Future<SpreadsheetInfo> getInfo(String spreadsheetId) async => SpreadsheetInfo(title: 'Expenditure', tabs: [
        for (final t in book.tabs.values)
          SheetTabInfo(sheetId: t.sheetId, title: t.title, index: t.index, rowCount: t.rows.length),
      ]);

  @override
  Future<GridTab> readTab(String spreadsheetId, SheetTabInfo info) async {
    tabReads++;
    return book.tabs[info.sheetId]!.copy();
  }

  @override
  Future<Map<int, String>> readMonthColors(String spreadsheetId) async => monthColors;

  @override
  Future<void> apply(String spreadsheetId, List<SheetEdit> edits) async {
    if (failNextApply) {
      failNextApply = false;
      throw Exception('network dropped');
    }
    // All or nothing: apply to copies, then swap in.
    final trial = GridWorkbook([for (final t in book.tabs.values) t.copy()]);
    trial.apply(edits);
    book.tabs
      ..clear()
      ..addAll(trial.tabs);
    batches++;
  }

  @override
  Future<int?> findTaggedSheetId(String spreadsheetId, String expenseId) async {
    for (final t in book.tabs.values) {
      if (t.rowTags.containsValue(expenseId)) return t.sheetId;
    }
    return null;
  }
}
