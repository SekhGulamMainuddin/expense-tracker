import 'package:drift/native.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_local_data_source.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';
import 'package:expense_tracker/features/interest/data/repositories/interest_repository_impl.dart';
import 'package:expense_tracker/features/interest/data/sheet/interest_sheet.dart';
import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/interest/presentation/cubit/interest_cubit.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sheet_sync/fake_sheets.dart';

/// Like the real tab: year merged down A, one row per quarter.
GridTab interestTab({int sheetId = 30}) => GridTab(
      sheetId: sheetId,
      title: InterestSheet.title,
      rows: [
        ['Year', 'Quarter', 'Amount'],
        [2024, 'April - June', 143], [null, 'July - Sept', 364], [null, 'Oct - Dec', 817],
        [2025, 'Jan - March', 1361], [null, 'April - June', 1691], [null, 'July - Sept', 1770], [null, 'Oct - Dec', 2138],
        [2026, 'Jan - March', 3532], [null, 'April - June', 4755], [null, 'July - Sept', 5708],
      ],
      merges: [const GridRange(1, 4, 0, 1), const GridRange(4, 8, 0, 1), const GridRange(8, 11, 0, 1)],
    );

/// Checks the tab still has one merged year cell per year block, in order.
void expectYearBlocks(GridTab tab) {
  final rows = InterestSheet.parse(tab);
  final byYear = <int, List<InterestSheetRow>>{};
  for (final r in rows) {
    byYear.putIfAbsent(r.quarter.year, () => []).add(r);
  }
  for (final MapEntry(key: year, value: list) in byYear.entries) {
    final start = list.first.row;
    expect(tab.cell(start, 0), year);
    expect(list.map((r) => r.row), List.generate(list.length, (i) => start + i), reason: '$year contiguous');
    expect(list.map((r) => r.quarter.number).toList(), [...list.map((r) => r.quarter.number)]..sort());
    if (list.length > 1) expect(tab.merges, contains(GridRange(start, start + list.length, 0, 1)));
  }
  final quarters = rows.map((r) => r.quarter).toList();
  expect(quarters, [...quarters]..sort());
}

class FakeNotifier implements InterestNotifier {
  List<PlannedReminder> scheduled = [];
  int permissionRequests = 0;

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async => scheduled = List.of(reminders);

  @override
  Future<void> requestPermission() async => permissionRequests++;
}

void main() {
  group('Quarter', () {
    test('due on the last day of the quarter', () {
      expect([1, 2, 3, 4].map((n) => Quarter(2026, n).dueDate),
          [DateTime(2026, 3, 31), DateTime(2026, 6, 30), DateTime(2026, 9, 30), DateTime(2026, 12, 31)]);
      expect(Quarter(2024, 1).dueDate, DateTime(2024, 3, 31));
    });

    test('of, next, keys and labels', () {
      expect(Quarter.of(DateTime(2026, 12, 12)), const Quarter(2026, 4));
      expect(Quarter.of(DateTime(2026, 4, 1)), const Quarter(2026, 2));
      expect(const Quarter(2026, 4).next, const Quarter(2027, 1));
      expect(Quarter.parseKey('2026-Q4'), const Quarter(2026, 4));
      expect(Quarter.parseKey('nope'), isNull);
      expect(const Quarter(2026, 3).sheetLabel, 'July - Sept');
      expect(const Quarter(2026, 4).label, 'Oct – Dec 2026');
    });

    test('notification ids are unique and in the feature\'s range', () {
      final ids = {
        for (var y = 2024; y <= 2060; y++)
          for (var n = 1; n <= 4; n++) Quarter(y, n).notificationId,
      };
      expect(ids, hasLength(37 * 4));
      expect(ids.every(LocalInterestNotifier.ownsId), isTrue);
    });

    test('status follows the credit date and delays', () {
      final q = InterestQuarter.pending(const Quarter(2026, 4));
      expect(q.statusOn(DateTime(2026, 12, 12)), InterestStatus.upcoming);
      expect(q.statusOn(DateTime(2026, 12, 31, 8)), InterestStatus.due);
      final delayed = InterestSchedule.delay(q, DateTime(2027, 1, 2));
      expect(delayed.statusOn(DateTime(2027, 1, 5)), InterestStatus.delayed);
      expect(delayed.statusOn(DateTime(2027, 1, 9)), InterestStatus.due);
      expect(q.copyWith(settledAt: DateTime(2027), amount: 1).statusOn(DateTime(2027, 2)), InterestStatus.settled);
    });
  });

  group('schedule', () {
    test('tracks every quarter after the latest known, up to now', () {
      expect(InterestSchedule.missing(const [], DateTime(2026, 12, 12)), [const Quarter(2026, 4)]);
      final settledQ1 = InterestQuarter.pending(const Quarter(2026, 1)).copyWith(settledAt: DateTime(2026, 4, 2));
      expect(InterestSchedule.missing([settledQ1], DateTime(2026, 12, 12)),
          [const Quarter(2026, 2), const Quarter(2026, 3), const Quarter(2026, 4)]);
      expect(InterestSchedule.missing([InterestQuarter.pending(const Quarter(2026, 4))], DateTime(2026, 12, 12)), isEmpty);
    });

    test('first reminder on the credit date at 10:00, then daily', () {
      final q = InterestQuarter.pending(const Quarter(2026, 4));
      expect(InterestSchedule.plan([q], DateTime(2026, 12, 12)),
          [PlannedReminder(quarter: q.quarter, firstAt: DateTime(2026, 12, 31, 10))]);
      expect(InterestSchedule.plan([q], DateTime(2026, 12, 31, 9)).single.firstAt, DateTime(2026, 12, 31, 10));
      expect(InterestSchedule.plan([q], DateTime(2026, 12, 31, 11)).single.firstAt, DateTime(2027, 1, 1, 10));
      expect(InterestSchedule.plan([q.copyWith(settledAt: DateTime(2027), amount: 5)], DateTime(2026, 12, 12)), isEmpty);
    });

    test('"Bank delayed" pauses a week; pressing again adds another week', () {
      final q = InterestQuarter.pending(const Quarter(2026, 4));
      final once = InterestSchedule.delay(q, DateTime(2027, 1, 2, 18));
      expect((once.remindFrom, once.delays), (DateTime(2027, 1, 9), 1));
      expect(InterestSchedule.plan([once], DateTime(2027, 1, 2, 18)).single.firstAt, DateTime(2027, 1, 9, 10));
      final twice = InterestSchedule.delay(once, DateTime(2027, 1, 3));
      expect(twice.remindFrom, DateTime(2027, 1, 16));
      // Delayed later, after the week ran out: a week from that day.
      final late = InterestSchedule.delay(once, DateTime(2027, 1, 12));
      expect(late.remindFrom, DateTime(2027, 1, 19));
    });
  });

  group('sheet tab', () {
    test('reads the real layout', () {
      final rows = InterestSheet.parse(interestTab());
      expect(rows, hasLength(10));
      expect((rows.first.quarter, rows.first.amount), (const Quarter(2024, 2), 143.0));
      expect((rows.last.quarter, rows.last.amount), (const Quarter(2026, 3), 5708.0));
      expect(InterestSheet.quarterOfLabel('Oct – Dec'), 4);
      expect(InterestSheet.quarterOfLabel('Jan - March'), 1);
    });

    test('a new quarter joins its year block, which stays merged', () {
      final tab = interestTab();
      tab.apply(InterestSheet.upsert(tab, const Quarter(2026, 4), 6100));
      expectYearBlocks(tab);
      expect(tab.rows[11].take(3), [null, 'Oct - Dec', 6100.0]);
      expect(tab.merges, contains(const GridRange(8, 12, 0, 1)));
    });

    test('a new year starts a new block', () {
      final tab = interestTab();
      tab.apply(InterestSheet.upsert(tab, const Quarter(2027, 1), 900));
      expectYearBlocks(tab);
      expect(tab.rows[11].take(3), [2027, 'Jan - March', 900.0]);
    });

    test('an earlier quarter goes first in its block, keeping the year on top', () {
      final tab = interestTab();
      tab.apply(InterestSheet.upsert(tab, const Quarter(2024, 1), 50));
      expectYearBlocks(tab);
      expect(tab.rows[1].take(3), [2024, 'Jan - March', 50.0]);
      expect(tab.rows[2][0], isNull);
    });

    test('an existing quarter is updated in place', () {
      final tab = interestTab();
      final before = tab.rows.length;
      tab.apply(InterestSheet.upsert(tab, const Quarter(2025, 2), 1700));
      expect(tab.rows.length, before);
      expect(tab.rows[5][2], 1700.0);
    });
  });

  group('repository', () {
    late AppDatabase db;
    late FakeSheets sheets;
    late FakeNotifier notifier;
    late DateTime now;
    late InterestRepositoryImpl repo;
    late InterestLocalDataSource local;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      sheets = FakeSheets([interestTab()]);
      notifier = FakeNotifier();
      now = DateTime(2026, 12, 12, 9);
      local = InterestLocalDataSource(db);
      repo = InterestRepositoryImpl(
        local: local,
        notifier: notifier,
        sheetLocal: SheetSyncLocalDataSource(db),
        gateway: sheets,
        clock: () => now,
      );
    });

    tearDown(() => db.close());

    /// Interest goes to the app's own sheet, once it exists.
    Future<void> linkSheet() async {
      final local = SheetSyncLocalDataSource(db);
      await local.setConnection(spreadsheetId: 'original', title: 'Expenditure');
      await local.setAppSheet(spreadsheetId: 'sheet', title: 'Expenditure (Expense Tracker)');
      await local.markAppSheetReady();
    }

    GridTab tab() => sheets.tab(InterestSheet.title);

    test('without a sheet: tracks this quarter and reminds on its credit date', () async {
      expect((await repo.refresh()).isSuccess, isTrue);

      final quarters = (await repo.quarters()).dataOrNull!;
      expect(quarters.single.quarter, const Quarter(2026, 4));
      expect(notifier.scheduled, [PlannedReminder(quarter: const Quarter(2026, 4), firstAt: DateTime(2026, 12, 31, 10))]);
    });

    test('with the sheet: imports the settled history, then tracks what follows', () async {
      await linkSheet();
      await repo.refresh();

      final quarters = (await repo.quarters()).dataOrNull!;
      expect(quarters, hasLength(11));
      expect(quarters.where((q) => q.isSettled), hasLength(10));
      expect(quarters.first.quarter, const Quarter(2026, 4));
      expect(quarters.first.isSettled, isFalse);
      expect(notifier.scheduled.single.quarter, const Quarter(2026, 4));
      expect(tab().rows, hasLength(11), reason: 'importing writes nothing back');
    });

    test('settling stops the reminder and writes the row to the sheet', () async {
      await linkSheet();
      await repo.refresh();
      now = DateTime(2026, 12, 31, 12);

      expect((await repo.settle(const Quarter(2026, 4), 6100)).isSuccess, isTrue);

      expect(notifier.scheduled, isEmpty);
      final q = (await local.get(const Quarter(2026, 4)))!;
      expect((q.amount, q.inSheet), (6100.0, true));
      expect(InterestSheet.parse(tab()).last.amount, 6100);
      expectYearBlocks(tab());
    });

    test('offline settle: written to the sheet on the next refresh', () async {
      await linkSheet();
      await repo.refresh();
      sheets.failNextApply = true;

      await repo.settle(const Quarter(2026, 4), 6100);
      expect((await local.get(const Quarter(2026, 4)))!.inSheet, isFalse);
      expect(notifier.scheduled, isEmpty, reason: 'settled locally regardless');

      await repo.refresh();
      expect((await local.get(const Quarter(2026, 4)))!.inSheet, isTrue);
      expect(InterestSheet.parse(tab()).where((r) => r.quarter == const Quarter(2026, 4)), hasLength(1));
    });

    test('"Bank delayed" moves the reminder a week on', () async {
      await repo.refresh();
      now = DateTime(2027, 1, 2, 18);

      await repo.delay(const Quarter(2026, 4));

      expect(notifier.scheduled.single.firstAt, DateTime(2027, 1, 9, 10));
    });

    test('a settlement typed into the sheet settles it in the app', () async {
      await linkSheet();
      await repo.refresh();
      tab().apply(InterestSheet.upsert(tab(), const Quarter(2026, 4), 6200));

      await repo.refresh();

      final q = (await local.get(const Quarter(2026, 4)))!;
      expect((q.isSettled, q.amount, q.inSheet), (true, 6200.0, true));
      expect(notifier.scheduled, isEmpty);
    });

    test('an amount corrected in the sheet is taken over', () async {
      await linkSheet();
      await repo.refresh();
      tab().rows[10][2] = 5800;

      await repo.refresh();

      expect((await local.get(const Quarter(2026, 3)))!.amount, 5800);
    });

    test('the next quarter is tracked once it starts', () async {
      await repo.refresh();
      await repo.settle(const Quarter(2026, 4), 6100);
      now = DateTime(2027, 1, 5);

      await repo.refresh();

      expect(notifier.scheduled, [PlannedReminder(quarter: const Quarter(2027, 1), firstAt: DateTime(2027, 3, 31, 10))]);
    });

    test('cubit: shows open quarters, settles and delays', () async {
      final cubit = InterestCubit(repo, clock: () => now);
      addTearDown(cubit.close);
      await cubit.load();
      final loaded = cubit.state as InterestLoaded;
      expect(loaded.open.single.quarter, const Quarter(2026, 4));
      expect(loaded.open.single.statusOn(now), InterestStatus.upcoming);

      now = DateTime(2027, 1, 1, 12);
      await cubit.delay(const Quarter(2026, 4));
      expect(cubit.state, isA<InterestNotice>());
      expect((cubit.state as InterestLoaded).open.single.statusOn(now), InterestStatus.delayed);

      await cubit.settle(const Quarter(2026, 4), 6100);
      final settled = cubit.state as InterestNotice;
      expect(settled.open, isEmpty);
      expect(settled.settled.single.amount, 6100);
      expect(notifier.scheduled, isEmpty);
    });

    test('permission is asked for once', () async {
      await repo.requestPermissionOnce();
      await repo.requestPermissionOnce();
      expect(notifier.permissionRequests, 1);
    });

    test('a sheet that cannot be reached still leaves reminders scheduled', () async {
      await linkSheet();
      sheets.book.tabs.clear(); // getInfo works, the tab is gone
      expect((await repo.refresh()).isSuccess, isTrue);
      expect(notifier.scheduled.single.quarter, const Quarter(2026, 4));
    });
  });
}
