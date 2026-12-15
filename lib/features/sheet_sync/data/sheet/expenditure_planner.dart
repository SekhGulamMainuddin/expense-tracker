import 'expenditure_parser.dart';
import 'grid_tab.dart';
import 'sheet_text.dart';

/// An expense as it appears in the sheet.
class SheetEntry {
  const SheetEntry({
    required this.expenseId,
    required this.date,
    required this.description,
    required this.amount,
    this.category,
  });

  final String expenseId;
  final DateTime date;
  final String description;
  final double amount;

  /// "Type › Subtype" for the Category column; null leaves it alone.
  final String? category;

  String get fingerprint => SheetText.fingerprint(date, description, amount, category: category);
}

/// Turns "add / change / remove this expense" into [SheetEdit]s that keep
/// the sheet looking hand-kept: the month name merged down column A, the
/// day label merged down column B, "n. description" numbering per day, the
/// month's colour on every row, and column E holding the month total on
/// every row of the month.
///
/// Whenever rows are added to or removed from a month, the month's A/B
/// merges are taken apart first and rebuilt afterwards. Inserting or
/// deleting rows at the edge of a merge does not resize it in Sheets, and
/// deleting a merge's top row would lose its label, so rebuilding is the
/// one way that is always right. Day labels are written back exactly as
/// they were typed.
class ExpenditurePlanner {
  const ExpenditurePlanner({required this.monthColors});

  /// Month 1–12 -> `#RRGGBB`, read from the "Color Code Rules" tab.
  final Map<int, String> monthColors;

  static const _colA = ExpenditureParser.colMonth;
  static const _colE = ExpenditureParser.colTotal;

  /// A new year tab copied from [template] (keeping column widths, fonts
  /// and the header) with every data row removed.
  List<SheetEdit> createYearTab({
    required GridTab template,
    required int templateRowCount,
    required int year,
    required int newSheetId,
  }) =>
      [
        AddTabCopy(template.sheetId, newSheetId: newSheetId, title: SheetText.yearTabTitle(year), index: template.index + 1),
        if (templateRowCount > 1) DeleteRows(newSheetId, 1, templateRowCount),
      ];

  List<SheetEdit> insert(ParsedTab tab, SheetEntry entry) {
    final sheetId = tab.grid.sheetId;
    final month = tab.monthBlock(entry.date.month);

    if (month == null) return _insertMonth(tab, entry);

    final days = _Layout.of(month);
    final existing = month.days.where((d) => d.day == entry.date.day).firstOrNull;
    final int row;
    final int number;
    if (existing != null) {
      // After the day's last item, before any blank rows that trail it.
      row = existing.items.isEmpty ? existing.start : existing.items.last.row + 1;
      number = existing.items.fold<int>(0, (n, i) => (i.number ?? 0) > n ? i.number! : n) + 1;
      days.growDayAt(month.days.indexOf(existing));
    } else {
      final next = month.days.indexWhere((d) => (d.day ?? d.sortKey) > entry.date.day);
      row = next == -1 ? month.end : month.days[next].start;
      number = 1;
      days.addDay(next == -1 ? days.days.length : next, SheetText.dayLabel(entry.date));
    }

    final newTotal = month.total + entry.amount;
    return [
      UnmergeCells(sheetId, GridRange(month.start, month.end, _colA, 2)),
      // The month's first row has no row of the same month above it, so it
      // takes its formatting from below instead.
      InsertRows(sheetId, row, inheritFromBefore: row != month.start),
      ...days.rewrite(sheetId, month.start, month.label, newTotal),
      SetValues(sheetId, row, ExpenditureParser.colDescription, [
        [SheetText.item(number, entry.description), entry.amount],
      ]),
      ?_category(sheetId, row, entry),
      if (monthColors[entry.date.month] case final color?) SetRowColor(sheetId, row, row + 1, color),
      TagRow(sheetId, row, entry.expenseId),
    ];
  }

  static SetValues? _category(int sheetId, int row, SheetEntry entry) => entry.category == null
      ? null
      : SetValues(sheetId, row, ExpenditureParser.colCategory, [
          [entry.category],
        ]);

  List<SheetEdit> _insertMonth(ParsedTab tab, SheetEntry entry) {
    final sheetId = tab.grid.sheetId;
    final later = tab.months.where((m) => (m.month ?? 0) > entry.date.month).firstOrNull;
    final row = later?.start ?? tab.dataEnd;
    return [
      InsertRows(sheetId, row, inheritFromBefore: later == null),
      SetValues(sheetId, row, _colA, [
        [
          SheetText.monthNames[entry.date.month - 1],
          SheetText.dayLabel(entry.date),
          SheetText.item(1, entry.description),
          entry.amount,
          entry.amount,
        ],
      ]),
      ?_category(sheetId, row, entry),
      if (monthColors[entry.date.month] case final color?) SetRowColor(sheetId, row, row + 1, color),
      TagRow(sheetId, row, entry.expenseId),
    ];
  }

  /// Same day: rewrite description and amount in place, and the total.
  List<SheetEdit> updateInPlace(ParsedTab tab, ParsedItem item, SheetEntry entry) {
    final sheetId = tab.grid.sheetId;
    final at = tab.locate(item.row)!;
    final number = item.number ?? at.day.items.indexOf(item) + 1;
    final oldAmount = item.isTotalLine ? 0 : (item.amount ?? 0);
    final newTotal = at.month.total - oldAmount + entry.amount;
    return [
      SetValues(sheetId, item.row, ExpenditureParser.colDescription, [
        [SheetText.item(number, entry.description), entry.amount],
      ]),
      ?_category(sheetId, item.row, entry),
      _totals(sheetId, at.month.start, at.month.end, newTotal),
    ];
  }

  List<SheetEdit> delete(ParsedTab tab, ParsedItem item) {
    final sheetId = tab.grid.sheetId;
    final at = tab.locate(item.row)!;
    final month = at.month;
    final dayIndex = month.days.indexOf(at.day);
    final days = _Layout.of(month)..shrinkDayAt(dayIndex);
    final removed = item.isTotalLine ? 0 : (item.amount ?? 0);

    final edits = <SheetEdit>[
      UnmergeCells(sheetId, GridRange(month.start, month.end, _colA, 2)),
      DeleteRows(sheetId, item.row, item.row + 1),
    ];
    if (days.rowCount > 0) {
      edits.addAll(days.rewrite(sheetId, month.start, month.label, month.total - removed));
    }
    // Close the gap in the day's numbering: "3." becomes "2." after "2." goes.
    final deletedNumber = item.number;
    if (deletedNumber != null) {
      for (final other in at.day.items) {
        final n = other.number;
        if (other.row > item.row && n != null && n > deletedNumber) {
          edits.add(SetValues(sheetId, other.row - 1, ExpenditureParser.colDescription, [
            [SheetText.renumber(other.rawText, n - 1)],
          ]));
        }
      }
    }
    return edits;
  }

  static SetValues _totals(int sheetId, int start, int end, double total) =>
      SetValues(sheetId, start, _colE, [for (var r = start; r < end; r++) [total]]);
}

/// The day blocks of one month as row counts, so the month can be laid out
/// again after a row is added or removed.
class _Layout {
  _Layout(this.days);

  factory _Layout.of(MonthBlock month) =>
      _Layout([for (final d in month.days) (label: d.label, rows: d.end - d.start)]);

  final List<({String label, int rows})> days;

  int get rowCount => days.fold(0, (n, d) => n + d.rows);

  void growDayAt(int index) => days[index] = (label: days[index].label, rows: days[index].rows + 1);

  void shrinkDayAt(int index) {
    final d = days[index];
    if (d.rows <= 1) {
      days.removeAt(index);
    } else {
      days[index] = (label: d.label, rows: d.rows - 1);
    }
  }

  void addDay(int index, String label) => days.insert(index, (label: label, rows: 1));

  /// Month label at the top of column A, each day label at the top of its
  /// rows in column B, merges over both, and the total down column E.
  List<SheetEdit> rewrite(int sheetId, int start, String monthLabel, double total) {
    final end = start + rowCount;
    final labels = <List<Object?>>[];
    final merges = <SheetEdit>[];
    var row = start;
    for (final day in days) {
      for (var i = 0; i < day.rows; i++) {
        labels.add([row == start ? monthLabel : null, i == 0 && day.label.isNotEmpty ? day.label : null]);
      }
      if (day.rows > 1) {
        merges.add(MergeCells(sheetId, GridRange(row, row + day.rows, 1, 2)));
      }
      row += day.rows;
    }
    return [
      SetValues(sheetId, start, 0, labels),
      if (end - start > 1) MergeCells(sheetId, GridRange(start, end, 0, 1)),
      ...merges,
      ExpenditurePlanner._totals(sheetId, start, end, total),
    ];
  }
}
