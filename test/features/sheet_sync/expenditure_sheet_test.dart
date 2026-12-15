import 'dart:math';

import 'package:expense_tracker/features/sheet_sync/data/sheet/expenditure_planner.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/sheet_text.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sheet_fixture.dart';

void main() {
  const planner = ExpenditurePlanner(monthColors: monthColors);

  SheetEntry entry(String id, DateTime date, String description, double amount) =>
      SheetEntry(expenseId: id, date: date, description: description, amount: amount);

  /// Plans [build] against [tab], applies it, and checks the result.
  GridTab run(GridTab tab, List<SheetEdit> Function(GridTab tab) build) {
    tab.apply(build(tab));
    expectWellFormed(tab);
    return tab;
  }

  group('SheetText', () {
    test('reads hand-typed day labels, rejects ranges', () {
      expect(SheetText.parseDay('12th December'), 12);
      expect(SheetText.parseDay('31st  January'), 31);
      expect(SheetText.parseDay('10th December '), 10);
      expect(SheetText.parseDay('7th Febraury'), 7);
      expect(SheetText.parseDay('25th - 29th July'), isNull);
      expect(SheetText.parseDay('August Total Expenses - 31481'), isNull);
      expect(SheetText.sortKeyOfDay('25th - 29th July'), 25);
    });

    test('ordinals', () {
      expect([1, 2, 3, 4, 11, 12, 13, 21, 22, 23, 31].map(SheetText.ordinal),
          ['1st', '2nd', '3rd', '4th', '11th', '12th', '13th', '21st', '22nd', '23rd', '31st']);
      expect(SheetText.dayLabel(DateTime(2026, 12, 12)), '12th December');
    });

    test('splits numbering in all the ways it is typed', () {
      expect(SheetText.splitItem('3. Dinner'), (number: 3, description: 'Dinner'));
      expect(SheetText.splitItem('1.Lunch'), (number: 1, description: 'Lunch'));
      expect(SheetText.splitItem('4, Daily Use Things'), (number: 4, description: 'Daily Use Things'));
      expect(SheetText.splitItem('Money Sent To Home'), (number: null, description: 'Money Sent To Home'));
      expect(SheetText.renumber('4, Daily Use Things', 3), '3, Daily Use Things');
    });

    test('tab titles and months', () {
      expect(SheetText.yearOfTab('2026 Expenditure'), 2026);
      expect(SheetText.yearOfTab('Credit Interest Payment'), isNull);
      expect(SheetText.parseMonth('Sept'), 9);
      expect(SheetText.parseMonth('december'), 12);
      expect(SheetText.parseMonth('Rules'), isNull);
    });
  });

  group('parser', () {
    test('groups rows under merged month and day labels', () {
      final p = parse(sample2026());

      expect(p.year, 2026);
      expect(p.months.map((m) => m.month), [1, 2, 4]);
      final jan = p.monthBlock(1)!;
      expect(jan.days.map((d) => d.day), [1, 2, 5]);
      expect(jan.days[1].items.map((i) => (i.number, i.description)),
          [(1, 'Dinner'), (2, 'Snacks'), (4, 'Daily Use Things')]);
      expect(jan.days[0].items[1].date, DateTime(2026, 1, 1));
      expect(jan.total, 1200 + 217 + 150 + 200 + 40 + 86 + 11000);
    });

    test('flags what it cannot read instead of guessing', () {
      final tab = sample2026()
        ..rows.add([null, null, 'Total 2026 Expenses', 99999, null])
        ..rows.add([null, '20th April', 'Forgot the amount', null, null]);
      final items = parse(tab).items.toList();

      final range = items.singleWhere((i) => i.description == 'Trip');
      expect(range.problem, contains('not a single day'));
      expect(items.singleWhere((i) => i.description.startsWith('Total')).isTotalLine, isTrue);
      expect(items.singleWhere((i) => i.description == 'Forgot the amount').problem, 'No amount');
      // Typo'd month word is fine: the month comes from the block.
      expect(items.where((i) => i.date == DateTime(2026, 2, 7)), hasLength(2));
    });

    test('month total includes date-range rows but not year-total lines', () {
      final tab = sample2026()..rows.add([null, null, 'Total 2026 Expenses', 99999, null]);
      final feb = parse(tab).monthBlock(2)!;
      expect(feb.total, 120 + 60 + 5000 + 300);
      expect(parse(tab).monthBlock(4)!.total, 250);
    });
  });

  group('grid model', () {
    GridTab small() => GridTab(sheetId: 1, title: 't', rows: [
          ['h'], ['a'], ['b'], ['c'], ['d'],
        ], merges: [const GridRange(1, 3, 0, 1)], rowTags: {2: 'x', 4: 'y'});

    test('inserting inside a merge widens it; at its edge does not', () {
      final inside = small()..apply([const InsertRows(1, 2)]);
      expect(inside.merges, [const GridRange(1, 4, 0, 1)]);
      final edge = small()..apply([const InsertRows(1, 3)]);
      expect(edge.merges, [const GridRange(1, 3, 0, 1)]);
      expect(edge.rowTags, {2: 'x', 5: 'y'});
    });

    test('deleting rows shrinks merges and moves tags', () {
      final tab = small()..apply([const DeleteRows(1, 1, 2)]);
      expect(tab.merges, isEmpty, reason: 'a one-cell merge is dropped');
      expect(tab.rowTags, {1: 'x', 3: 'y'});
    });

    test('rejects what Sheets rejects', () {
      expect(() => small().apply([const MergeCells(1, GridRange(2, 4, 0, 1))]), throwsStateError);
      expect(() => small().apply([const UnmergeCells(1, GridRange(2, 3, 0, 1))]), throwsStateError);
      expect(() => small().apply([const InsertRows(1, 0)]), throwsStateError);
    });

    test('merging keeps only the top-left value', () {
      final tab = small()..apply([const MergeCells(1, GridRange(3, 5, 0, 1))]);
      expect(tab.cell(3, 0), 'c');
      expect(tab.cell(4, 0), isNull);
    });
  });

  group('planner: insert', () {
    test('into an existing day: next number, merges grow, total and colour', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('7', DateTime(2026, 1, 1), 'Snacks', 30)));
      final day = parse(tab).monthBlock(1)!.days.first;

      expect(day.items.map((i) => i.rawText), ['1. Donations', '2. Lunch', '3. Dinner', '4. Snacks']);
      expect(day.items.last.tag, '7');
      expect(day.items.last.amount, 30);
      expect(parse(tab).monthBlock(1)!.total, 12893 + 30);
    });

    test('numbering continues after hand-typed gaps', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('8', DateTime(2026, 1, 2), 'Tea', 10)));
      expect(parse(tab).monthBlock(1)!.days[1].items.last.rawText, '5. Tea');
    });

    test('a new day lands in date order, with its label', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('9', DateTime(2026, 1, 3), 'Cab', 99)));
      final jan = parse(tab).monthBlock(1)!;

      expect(jan.days.map((d) => d.label), ['1st January', '2nd January', '3rd January', '5th January']);
      expect(jan.days[2].items.single.rawText, '1. Cab');
    });

    test('a new first day of the month keeps the month label on top', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('10', DateTime(2026, 2, 1), 'Fee', 500)));
      final feb = parse(tab).monthBlock(2)!;

      expect(feb.days.first.label, '1st February');
      expect(tab.text(feb.start, 0), 'February');
      expect(parse(tab).monthBlock(1)!.days.last.label, '5th January', reason: 'January untouched');
    });

    test('a day after a date-range block sorts by the range start', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('11', DateTime(2026, 2, 11), 'Tea', 20)));
      expect(parse(tab).monthBlock(2)!.days.map((d) => d.label),
          ['7th Febraury', '10th - 12th February', '11th February', '14th February']);
    });

    test('a missing month goes between its neighbours, in its colour', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('12', DateTime(2026, 3, 9), 'Gym', 800)));
      final p = parse(tab);

      expect(p.months.map((m) => m.label), ['January', 'February', 'March', 'April']);
      expect(tab.rowColors[p.monthBlock(3)!.start], monthColors[3]);
      expect(p.monthBlock(3)!.days.single.items.single.tag, '12');
    });

    test('a month after the last one is appended', () {
      final tab = run(sample2026(), (t) => planner.insert(parse(t), entry('13', DateTime(2026, 12, 31), 'Party', 1500)));
      expect(parse(tab).months.last.label, 'December');
    });

    test('into a brand-new year tab copied from the last one', () {
      final book = GridWorkbook([sample2026()]);
      final template = book.tabs[1]!;
      book.apply(planner.createYearTab(
        template: template, templateRowCount: template.rows.length, year: 2027, newSheetId: 42));
      final fresh = book.tabs[42]!;
      expect(fresh.title, '2027 Expenditure');
      expect(fresh.rows, hasLength(1), reason: 'header only');
      expect(fresh.rowTags, isEmpty);
      expect(fresh.merges, isEmpty);

      run(fresh, (t) => planner.insert(parse(t), entry('14', DateTime(2027, 1, 1), 'New year', 100)));
      expect(fresh.rows[1], ['January', '1st January', '1. New year', 100.0, 100.0, null]);
    });
  });

  group('planner: delete and update', () {
    GridTab withTag(int row, String id) => sample2026()..rowTags[row] = id;

    test('deleting a middle item renumbers the rest of the day', () {
      final tab = withTag(2, 'a'); // 2nd item of 1st January
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('a')!));

      expect(parse(tab).monthBlock(1)!.days.first.items.map((i) => i.rawText), ['1. Donations', '2. Dinner']);
    });

    test('deleting a day\'s first row keeps the day label', () {
      final tab = withTag(4, 'b'); // first row of 2nd January
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('b')!));

      final day = parse(tab).monthBlock(1)!.days[1];
      expect(day.label, '2nd January');
      expect(day.items.map((i) => i.rawText), ['1.Snacks', '3, Daily Use Things']);
    });

    test('deleting a month\'s first row keeps the month label', () {
      final tab = withTag(1, 'c');
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('c')!));
      expect(tab.text(1, 0), 'January');
      expect(parse(tab).monthBlock(1)!.days.first.items.first.rawText, '1. Lunch');
    });

    test('deleting a day\'s only item removes the day', () {
      final tab = withTag(7, 'd'); // 5th January
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('d')!));
      expect(parse(tab).monthBlock(1)!.days.map((d) => d.label), ['1st January', '2nd January']);
    });

    test('deleting a month\'s only row removes the month', () {
      final tab = sample2026();
      final aprilRow = parse(tab).monthBlock(4)!.start;
      tab.rowTags[aprilRow] = 'e';
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('e')!));
      expect(parse(tab).months.map((m) => m.label), ['January', 'February']);
    });

    test('tags below a deletion move up with their rows', () {
      final tab = withTag(2, 'gone')..rowTags[8] = 'stays';
      final before = parse(tab).itemTagged('stays')!.rawText;
      run(tab, (t) => planner.delete(parse(t), parse(t).itemTagged('gone')!));
      expect(parse(tab).itemTagged('stays')!.rawText, before);
    });

    test('same-day update rewrites text, amount and total in place', () {
      final tab = withTag(2, 'u');
      final rowsBefore = tab.rows.length;
      run(tab, (t) => planner.updateInPlace(parse(t), parse(t).itemTagged('u')!,
          entry('u', DateTime(2026, 1, 1), 'Lunch with team', 400)));

      final item = parse(tab).itemTagged('u')!;
      expect(item.rawText, '2. Lunch with team');
      expect(item.amount, 400);
      expect(tab.rows.length, rowsBefore);
      expect(parse(tab).monthBlock(1)!.total, 12893 - 217 + 400);
    });
  });

  test('stays well-formed through 300 random adds, edits and deletes', () {
    final random = Random(7);
    final tab = sample2026();
    final expected = <String, SheetEntry>{};
    for (var step = 0; step < 300; step++) {
      final p = parse(tab);
      final roll = random.nextInt(10);
      if (expected.isEmpty || roll < 5) {
        final e = entry('id$step', DateTime(2026, 1 + random.nextInt(12), 1 + random.nextInt(28)),
            'Item $step', (1 + random.nextInt(500)).toDouble());
        tab.apply(planner.insert(p, e));
        expected[e.expenseId] = e;
      } else {
        final id = expected.keys.elementAt(random.nextInt(expected.length));
        final item = p.itemTagged(id)!;
        if (roll < 8) {
          tab.apply(planner.delete(p, item));
          expected.remove(id);
        } else {
          final old = expected[id]!;
          final e = entry(id, old.date, '${old.description}*', old.amount + 1);
          tab.apply(planner.updateInPlace(p, item, e));
          expected[id] = e;
        }
      }
      expectWellFormed(tab);
    }
    // Every expense is where it should be, with the right text and amount.
    final p = parse(tab);
    for (final e in expected.values) {
      final item = p.itemTagged(e.expenseId)!;
      expect((item.date, item.description, item.amount), (e.date, e.description, e.amount));
    }
    expect(p.items.where((i) => i.tag != null), hasLength(expected.length));
  });
}
