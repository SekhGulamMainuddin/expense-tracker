import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/sheet_text.dart';

/// The "Credit Interest Payment" tab: Year (merged down column A for each
/// year), Quarter ("Jan - March", "April - June", "July - Sept",
/// "Oct - Dec") and Amount.
abstract final class InterestSheet {
  static const title = 'Credit Interest Payment';

  /// Quarter of a label by its first month: "Oct - Dec" -> 4.
  static int? quarterOfLabel(String? label) {
    final first = label?.split(RegExp(r'[\s\-–]+')).firstWhere((w) => w.isNotEmpty, orElse: () => '');
    final month = SheetText.parseMonth(first);
    return month == null ? null : (month - 1) ~/ 3 + 1;
  }

  static List<InterestSheetRow> parse(GridTab tab) {
    final rows = <InterestSheetRow>[];
    int? year;
    var blockStart = 1;
    for (var r = 1; r < tab.rows.length; r++) {
      final yearText = tab.text(r, 0);
      final parsedYear = int.tryParse(yearText ?? '');
      if (parsedYear != null) {
        year = parsedYear;
        blockStart = r;
      }
      final quarter = quarterOfLabel(tab.text(r, 1));
      final amount = SheetText.parseAmount(tab.cell(r, 2));
      if (year == null || quarter == null) continue;
      rows.add(InterestSheetRow(row: r, yearStart: blockStart, quarter: Quarter(year, quarter), amount: amount));
    }
    return rows;
  }

  /// Writes [amount] for [quarter]: overwrites its row if there is one,
  /// otherwise inserts a row in order, inside the year's block (re-merging
  /// the year cell) or as a new year block.
  static List<SheetEdit> upsert(GridTab tab, Quarter quarter, double amount) {
    final id = tab.sheetId;
    final rows = parse(tab);
    final existing = rows.where((r) => r.quarter == quarter).firstOrNull;
    if (existing != null) {
      return [
        SetValues(id, existing.row, 2, [
          [amount],
        ]),
      ];
    }

    final sameYear = rows.where((r) => r.quarter.year == quarter.year).toList();
    if (sameYear.isEmpty) {
      final later = rows.where((r) => r.quarter.year > quarter.year).firstOrNull;
      final at = later?.yearStart ?? _end(tab);
      return [
        InsertRows(id, at, inheritFromBefore: at > 1 || later == null),
        SetValues(id, at, 0, [
          [quarter.year, quarter.sheetLabel, amount],
        ]),
      ];
    }

    final start = sameYear.first.yearStart;
    final end = sameYear.last.row + 1;
    final before = sameYear.where((r) => r.quarter < quarter).lastOrNull;
    final at = before == null ? start : before.row + 1;
    return [
      UnmergeCells(id, GridRange(start, end, 0, 1)),
      InsertRows(id, at, inheritFromBefore: at != start),
      SetValues(id, start, 0, [
        for (var r = start; r <= end; r++) [r == start ? quarter.year : null],
      ]),
      SetValues(id, at, 1, [
        [quarter.sheetLabel, amount],
      ]),
      MergeCells(id, GridRange(start, end + 1, 0, 1)),
    ];
  }

  static int _end(GridTab tab) {
    for (var r = tab.rows.length - 1; r >= 1; r--) {
      if (tab.rows[r].any((v) => v != null && '$v'.trim().isNotEmpty)) return r + 1;
    }
    return 1;
  }
}

class InterestSheetRow {
  const InterestSheetRow({required this.row, required this.yearStart, required this.quarter, required this.amount});

  final int row;

  /// First row of this year's block.
  final int yearStart;
  final Quarter quarter;
  final double? amount;
}
