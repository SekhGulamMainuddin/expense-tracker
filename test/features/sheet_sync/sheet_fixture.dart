import 'package:expense_tracker/features/sheet_sync/data/sheet/expenditure_parser.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:flutter_test/flutter_test.dart';

/// Month colours as in the "Color Code Rules" tab.
const monthColors = {
  1: '#E3F2FD', 2: '#F3E5F5', 3: '#E8F5E9', 4: '#FCE4EC', 5: '#C8E6C9', 6: '#E1F5FE',
  7: '#FFF9C4', 8: '#FFE0B2', 9: '#FBE9E7', 10: '#FFCCBC', 11: '#E1BEE7', 12: '#CFD8DC',
};

typedef Day = (String label, List<(String text, num? amount)> items);
typedef Month = (String label, int month, List<Day> days);

/// Lays [months] out the way the hand-kept sheet does: month merged down A,
/// day merged down B, total repeated down E, one colour per month.
GridTab buildTab(String title, List<Month> months, {int sheetId = 1, int index = 0, Map<int, String>? tags}) {
  final rows = <List<Object?>>[
    ['Month', 'Date', 'Description', 'Amount', 'Monthly Total'],
  ];
  final merges = <GridRange>[];
  final colors = <int, String>{};
  for (final (label, month, days) in months) {
    final start = rows.length;
    final total = days.expand((d) => d.$2).fold<num>(0, (s, i) => s + (i.$2 ?? 0));
    for (final (dayLabel, items) in days) {
      final dayStart = rows.length;
      for (var i = 0; i < items.length; i++) {
        rows.add([rows.length == start ? label : null, i == 0 ? dayLabel : null, items[i].$1, items[i].$2, total]);
        colors[rows.length - 1] = monthColors[month]!;
      }
      if (items.length > 1) merges.add(GridRange(dayStart, rows.length, 1, 2));
    }
    if (rows.length - start > 1) merges.add(GridRange(start, rows.length, 0, 1));
  }
  return GridTab(sheetId: sheetId, title: title, index: index, rows: rows, merges: merges, rowColors: colors, rowTags: tags);
}

/// A tab shaped like the real one, including its irregular rows.
GridTab sample2026({int sheetId = 1}) => buildTab('2026 Expenditure', sheetId: sheetId, [
      ('January', 1, [
        ('1st January', [('1. Donations', 1200), ('2. Lunch', 217), ('3. Dinner', 150)]),
        ('2nd January', [('1. Dinner', 200), ('2.Snacks', 40), ('4, Daily Use Things', 86)]),
        ('5th January', [('1. PG Rent', 11000)]),
      ]),
      ('February', 2, [
        ('7th Febraury', [('1. Lunch', 120), ('2. Travel', 60)]),
        ('10th - 12th February', [('1. Trip', 5000)]),
        ('14th February', [('1. Dinner', 300)]),
      ]),
      ('April', 4, [
        ('3rd April', [('1. Movie', 250)]),
      ]),
    ]);

/// Checks that a tab still looks hand-kept, whatever edits produced it.
void expectWellFormed(GridTab tab) {
  final parsed = const ExpenditureParser().parse(tab);
  for (final month in parsed.months) {
    final rows = month.end - month.start;
    expect(tab.text(month.start, 0), month.label, reason: 'month label at top of ${month.label}');
    for (var r = month.start + 1; r < month.end; r++) {
      expect(tab.cell(r, 0), isNull, reason: 'only the top of ${month.label} has a label');
    }
    if (rows > 1) {
      expect(tab.merges, contains(GridRange(month.start, month.end, 0, 1)), reason: '${month.label} merged in A');
    }
    for (final day in month.days) {
      if (day.end - day.start > 1) {
        expect(tab.merges, contains(GridRange(day.start, day.end, 1, 2)), reason: '"${day.label}" merged in B');
      }
    }
    for (var r = month.start; r < month.end; r++) {
      expect(tab.cell(r, 4), month.total, reason: 'row $r of ${month.label} shows the month total');
      if (month.month != null) {
        expect(tab.rowColors[r], monthColors[month.month], reason: 'row $r has ${month.label} colour');
      }
    }
  }
  // Merges never overlap.
  for (var i = 0; i < tab.merges.length; i++) {
    for (var j = i + 1; j < tab.merges.length; j++) {
      expect(tab.merges[i].overlaps(tab.merges[j]), isFalse, reason: '${tab.merges[i]} vs ${tab.merges[j]}');
    }
  }
}

ParsedTab parse(GridTab tab) => const ExpenditureParser().parse(tab);
