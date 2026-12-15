import 'grid_tab.dart';
import 'sheet_text.dart';

/// Reads a "`<year>` Expenditure" tab into month blocks, day blocks and items.
///
/// The layout, as kept by hand: column A holds the month name at the top of
/// a block of rows (merged), column B the day label ("12th December") at the
/// top of that day's rows (merged), C a numbered description ("1. Lunch"),
/// D the amount and E the month total. Merges only show the value in their
/// top cell, so a row with an empty A or B belongs to the block above.
///
/// Hand-kept data is irregular, so nothing here throws: a row that cannot be
/// read is still returned, with a [ParsedItem.problem] saying why.
class ExpenditureParser {
  const ExpenditureParser();

  static const colMonth = 0;
  static const colDay = 1;
  static const colDescription = 2;
  static const colAmount = 3;
  static const colTotal = 4;

  /// "Type › Subtype": only in the sheet the app keeps; empty elsewhere.
  static const colCategory = 5;

  ParsedTab parse(GridTab grid) {
    final year = SheetText.yearOfTab(grid.title) ?? 0;
    final dataEnd = _dataEnd(grid);
    final months = <MonthBlock>[];
    MonthBlock? month;
    DayBlock? day;

    for (var r = 1; r < dataEnd; r++) {
      final monthText = grid.text(r, colMonth);
      if (monthText != null) {
        month?.end = r;
        day?.end = r;
        day = null;
        month = MonthBlock(label: monthText, month: SheetText.parseMonth(monthText), start: r);
        months.add(month);
      }
      if (month == null) continue; // Rows above the first month.

      final dayText = grid.text(r, colDay);
      if (dayText != null || day == null) {
        day?.end = r;
        final label = dayText ?? '';
        day = DayBlock(label: label, day: SheetText.parseDay(label), sortKey: SheetText.sortKeyOfDay(label), start: r);
        month.days.add(day);
      }

      final descriptionText = grid.text(r, colDescription);
      final amount = SheetText.parseAmount(grid.cell(r, colAmount));
      final tag = grid.rowTags[r];
      if (descriptionText == null && amount == null && tag == null) continue;

      final split = descriptionText == null ? null : SheetText.splitItem(descriptionText);
      final description = split?.description ?? '';
      final currentDay = day;
      final problem = _problem(month, currentDay, split?.number, description, amount);

      currentDay.items.add(ParsedItem(
        row: r,
        number: split?.number,
        description: description,
        rawText: descriptionText ?? '',
        amount: amount,
        tag: tag,
        category: grid.text(r, colCategory),
        problem: problem,
        // Known even when the row is incomplete, so an emptied or half-typed
        // row can still be placed.
        date: _date(year, month.month, currentDay.day),
      ));
    }
    month?.end = dataEnd;
    day?.end = dataEnd;
    return ParsedTab(grid: grid, year: year, months: months, dataEnd: dataEnd);
  }

  static String? _problem(MonthBlock month, DayBlock day, int? number, String description, double? amount) {
    if (month.month == null) return 'Unknown month "${month.label}"';
    if (day.day == null) {
      return day.label.isEmpty ? 'No date' : 'Date "${day.label.trim()}" is not a single day';
    }
    if (description.isEmpty && amount == null) return 'Empty row';
    if (description.isEmpty) return 'No description';
    if (amount == null) return 'No amount';
    if (number == null && description.toLowerCase().contains('total')) {
      return ParsedItem.totalLineProblem;
    }
    return null;
  }

  static DateTime? _date(int year, int? month, int? day) {
    if (year == 0 || month == null || day == null) return null;
    final date = DateTime(year, month, day);
    return date.month == month ? date : null; // "31st February"
  }

  static int _dataEnd(GridTab grid) {
    var end = 1;
    for (var r = grid.rows.length - 1; r >= 1; r--) {
      if (grid.rows[r].take(colTotal).any((v) => v != null && '$v'.trim().isNotEmpty)) {
        end = r + 1;
        break;
      }
    }
    for (final r in grid.rowTags.keys) {
      if (r + 1 > end) end = r + 1;
    }
    return end;
  }
}

class ParsedTab {
  ParsedTab({required this.grid, required this.year, required this.months, required this.dataEnd});

  final GridTab grid;
  final int year;
  final List<MonthBlock> months;

  /// One past the last row with content.
  final int dataEnd;

  Iterable<ParsedItem> get items => months.expand((m) => m.days).expand((d) => d.items);

  /// The first block for [month]; hand-kept sheets have one per month.
  MonthBlock? monthBlock(int month) {
    for (final m in months) {
      if (m.month == month) return m;
    }
    return null;
  }

  ParsedItem? itemTagged(String expenseId) {
    for (final item in items) {
      if (item.tag == expenseId) return item;
    }
    return null;
  }

  ({MonthBlock month, DayBlock day, ParsedItem item})? locate(int row) {
    for (final m in months) {
      for (final d in m.days) {
        for (final i in d.items) {
          if (i.row == row) return (month: m, day: d, item: i);
        }
      }
    }
    return null;
  }
}

class MonthBlock {
  MonthBlock({required this.label, required this.month, required this.start});

  /// What column E shows: every amount in the block, including rows the app
  /// cannot turn into expenses (date ranges), except year-total lines.
  double get total => days
      .expand((d) => d.items)
      .where((i) => i.amount != null && !i.isTotalLine)
      .fold(0, (sum, i) => sum + i.amount!);

  final String label;
  final int? month;
  final int start;

  /// One past the block's last row.
  late int end;
  final List<DayBlock> days = [];
}

class DayBlock {
  DayBlock({required this.label, required this.day, required this.sortKey, required this.start});

  /// Exactly as typed, so a rewrite never changes it.
  final String label;
  final int? day;
  final int sortKey;
  final int start;
  late int end;
  final List<ParsedItem> items = [];
}

class ParsedItem {
  ParsedItem({
    required this.row,
    required this.number,
    required this.description,
    required this.rawText,
    required this.amount,
    required this.tag,
    this.category,
    required this.problem,
    required this.date,
  });

  final int row;
  final int? number;

  /// Without the number prefix.
  final String description;

  /// Column C exactly as typed.
  final String rawText;
  final double? amount;

  /// Expense id from the row's hidden tag, if the app owns this row.
  final String? tag;

  /// Column F as typed ("Food & Drinks › Snacks"), in the app's sheet.
  final String? category;

  /// Why the row cannot become an expense; `null` if it can.
  final String? problem;
  final DateTime? date;

  bool get readable => problem == null;

  bool get isEmpty => problem == 'Empty row';

  bool get isTotalLine => problem == totalLineProblem;

  static const totalLineProblem = 'Looks like a total, not an expense';

  String? get fingerprint =>
      readable ? SheetText.fingerprint(date!, description, amount!, category: category) : null;

  /// Without the Category column: what an expense is recognised by when
  /// importing from the user's own sheet.
  String? get contentFingerprint => readable ? SheetText.fingerprint(date!, description, amount!) : null;
}
