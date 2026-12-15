import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_local_data_source.dart';
import 'package:expense_tracker/features/backup/data/models/backup_manifest.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/repositories/sheet_sync_repository_impl.dart';
import 'package:expense_tracker/features/category_cleanup/domain/entities/cleanup_entities.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/expenditure_parser.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sheets.dart';
import 'sheet_fixture.dart';

const sheetUrl = 'https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit#gid=0';

void main() {
  late AppDatabase db;
  late SheetSyncLocalDataSource local;
  late FakeSheets sheets;
  late SheetSyncRepositoryImpl repo;
  late DateTime now;
  late int food, travel, bills;

  T ok<T>(dynamic result) {
    expect(result.failureOrNull?.message, isNull);
    return result.dataOrNull as T;
  }

  /// The synced sheet: the app's copy once it exists, else the user's own.
  GridTab tab2026() => sheets.tab('2026 Expenditure');

  Future<int> addInApp(DateTime date, String title, double amount, {int? category, Currency currency = Currency.inr}) =>
      db.expenseDao.addExpense(
          amount: amount, baseAmount: amount, title: title, categoryId: category ?? food, currency: currency, date: date);

  Future<Map<String, Object?>> expenseRow(int id) async =>
      (await db.customSelect('SELECT * FROM expenses WHERE id = ?', variables: [Variable(id)]).getSingle()).data;

  Future<void> connectAndImport([Map<String, int> rules = const {}]) async {
    ok(await repo.connect(sheetUrl));
    ok(await repo.runImport(categoryByDescription: rules));
    ok(await repo.createAppSheet());
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    local = SheetSyncLocalDataSource(db);
    food = await db.expenseDao.createCategory(title: 'Food & Drinks', icon: 'restaurant', color: 1);
    travel = await db.expenseDao.createCategory(title: 'Travel', icon: 'car', color: 2);
    bills = await db.expenseDao.createCategory(title: 'Bills', icon: 'bill', color: 3);
    sheets = FakeSheets([
      buildTab('2025 Expenditure', sheetId: 5, index: 0, [
        ('December', 12, [
          ('30th December', [('1. Lunch', 100), ('2. Cab', 80)]),
        ]),
      ]),
      sample2026(sheetId: 6).copy(index: 1),
    ]);
    now = DateTime(2026, 12, 12, 20);
    repo = SheetSyncRepositoryImpl(local: local, gateway: sheets, clock: () => now);
  });

  tearDown(() => db.close());

  group('connect', () {
    test('accepts a Sheets URL or a bare id, rejects anything else', () {
      expect(SheetSyncRepositoryImpl.spreadsheetIdFrom(sheetUrl), '1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789');
      expect(SheetSyncRepositoryImpl.spreadsheetIdFrom(' 1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789 '),
          '1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789');
      expect(SheetSyncRepositoryImpl.spreadsheetIdFrom('https://example.com/x'), isNull);
    });

    test('refuses a sheet without year tabs', () async {
      sheets.book.tabs.clear();
      final result = await repo.connect(sheetUrl);
      expect(result.failureOrNull?.message, contains('2026 Expenditure'));
      expect(await local.getConnection(), isNull);
    });

    test('changes are queued only once the app sheet exists, starting from empty', () async {
      await addInApp(DateTime(2026, 12, 1), 'Before linking', 10);
      ok(await repo.connect(sheetUrl));
      ok(await repo.runImport(categoryByDescription: const {}));
      await addInApp(DateTime(2026, 12, 2), 'Before the app sheet', 10);
      expect(await local.countPending(), 0, reason: "the user's own sheet is never written to");

      ok(await repo.createAppSheet());
      await addInApp(DateTime(2026, 12, 3), 'After', 10);
      expect(await local.countPending(), 1);
    });

    test('sync does nothing until the history is imported', () async {
      ok(await repo.connect(sheetUrl));
      await addInApp(DateTime(2026, 12, 2), 'Waiting', 10);
      final report = ok<SyncReport>(await repo.sync());
      expect(report.ran, isFalse);
      expect(sheets.batches, 0);
    });
  });

  group('import', () {
    test('preview counts rows, groups descriptions and suggests categories', () async {
      ok(await repo.connect(sheetUrl));
      await addInApp(DateTime(2026, 1, 5), 'PG Rent', 11000, category: bills); // already in the app

      final preview = ok<ImportPreview>(await repo.previewImport());

      expect(preview.tabs, ['2025 Expenditure', '2026 Expenditure']);
      expect(preview.readableRows, 2 + 11, reason: 'the date-range row is unreadable');
      expect(preview.alreadyInApp, 1);
      expect(preview.unreadable.single.reason, contains('not a single day'));
      expect(preview.unreadable.single.row, greaterThan(1));
      final lunch = preview.groups.firstWhere((g) => g.key == 'lunch');
      expect(lunch.count, 3);
      expect(lunch.suggestedCategoryId, food);
      expect(preview.groups.firstWhere((g) => g.key == 'cab').suggestedCategoryId, travel);
      expect(preview.groups.first.count, greaterThanOrEqualTo(preview.groups.last.count));
    });

    test('creates the expenses and leaves the user\'s sheet untouched', () async {
      ok(await repo.connect(sheetUrl));
      final count = ok<int>(await repo.runImport(categoryByDescription: {'donations': bills}));

      expect(count, 13);
      final rows = await db.customSelect('SELECT * FROM expenses ORDER BY date, id').get();
      expect(rows, hasLength(13));
      final donation = rows.singleWhere((r) => r.data['title'] == 'Donations').data;
      expect(donation['category_id'], bills);
      expect(donation['base_amount'], 1200.0);
      expect(DateTime.fromMillisecondsSinceEpoch((donation['date'] as int) * 1000), DateTime(2026, 1, 1));
      expect(rows.where((r) => r.data['title'] == 'Trip'), isEmpty, reason: 'date-range row not imported');

      expect(sheets.originalBatches, 0, reason: 'nothing written to the original');
      expect(sheets.originalTab('2026 Expenditure').rowTags, isEmpty);
      expect(await local.allLinks(), isEmpty);
      expect(await local.countPending(), 0);
      expect(await local.rules(), {'donations': bills});
    });

    test('the app sheet is a tagged copy with a Category column; the original only loses old tags', () async {
      // Tags an older version of the app left in the original.
      sheets.originalTab('2026 Expenditure').rowTags[2] = '999';
      ok(await repo.connect(sheetUrl));
      ok(await repo.runImport(categoryByDescription: {'donations': bills}));
      final originalRows = [for (final r in sheets.originalTab('2026 Expenditure').rows) List.of(r)];

      final title = ok<String>(await repo.createAppSheet());

      expect(title, contains('(Expense Tracker)'));
      final copy = tab2026();
      expectWellFormed(copy);
      expect(copy.rowTags, hasLength(11), reason: 'every importable row');
      expect(sheets.appTab('2025 Expenditure').rowTags, hasLength(2));
      expect(copy.text(0, ExpenditureParser.colCategory), 'Category');
      final donation = parse(copy).items.singleWhere((i) => i.description == 'Donations');
      expect(donation.category, 'Bills');
      expect(parse(copy).items.where((i) => i.rawText == '1. Trip' && !i.readable), hasLength(1),
          reason: 'unreadable rows are copied as they are');

      expect((await local.allLinks()).values.every((l) => l.confirmed), isTrue);
      expect(await local.countPending(), 0);
      expect(sheets.originalTab('2026 Expenditure').rowTags, isEmpty, reason: 'old tags removed');
      expect([for (final r in sheets.originalTab('2026 Expenditure').rows) List.of(r)], originalRows, reason: 'values untouched');
      expect(ok<SheetSyncStatus>(await repo.getStatus()).appSheetTitle, title);
    });

    test('an expense already in the app is linked, not duplicated', () async {
      final existing = await addInApp(DateTime(2026, 1, 5), 'PG Rent', 11000, category: bills);
      await connectAndImport();

      final rent = await db.customSelect("SELECT id FROM expenses WHERE title = 'PG Rent'").get();
      expect(rent.single.data['id'], existing);
      expect(tab2026().rowTags.containsValue('$existing'), isTrue);
    });

    test('expenses added before the app sheet existed are written into it', () async {
      ok(await repo.connect(sheetUrl));
      ok(await repo.runImport(categoryByDescription: const {}));
      final id = await addInApp(DateTime(2026, 1, 2, 9), 'Tea', 15);

      ok(await repo.createAppSheet());

      final item = parse(tab2026()).itemTagged('$id');
      expect(item?.rawText, '5. Tea');
      expect(item?.category, 'Food & Drinks');
      expect(await local.countPending(), 0);
    });

    test('a set-up that failed half way is finished by trying again, on the same copy', () async {
      ok(await repo.connect(sheetUrl));
      ok(await repo.runImport(categoryByDescription: const {}));
      sheets.failNextApply = true; // the first write to the copy drops

      expect((await repo.createAppSheet()).isFailure, isTrue);
      expect(ok<SheetSyncStatus>(await repo.getStatus()).hasAppSheet, isFalse);
      expect((await repo.sync()).dataOrNull?.ran, isFalse, reason: 'not synced until set up');

      ok(await repo.createAppSheet());

      expect(sheets.created, hasLength(1), reason: 'no second copy');
      expect(tab2026().rowTags, hasLength(11));
      expect(await db.customSelect('SELECT id FROM expenses').get(), hasLength(13));
    });

    test('right after the import, a sync changes nothing', () async {
      await connectAndImport();
      final before = sheets.batches;

      final report = ok<SyncReport>(await repo.sync());

      expect(report.changes, 0);
      expect(sheets.batches, before);
    });

  });

  group('app -> sheet', () {
    setUp(() => connectAndImport());

    test('a new expense appears in its day, numbered, with totals and colour', () async {
      final id = await addInApp(DateTime(2026, 1, 2, 13), 'Tea', 15);

      final report = ok<SyncReport>(await repo.sync());

      expect(report.writtenToSheet, 1);
      final item = parse(tab2026()).itemTagged('$id')!;
      expect(item.rawText, '5. Tea');
      expect(item.date, DateTime(2026, 1, 2));
      expectWellFormed(tab2026());
      expect(await local.countPending(), 0);
    });

    test('a blank title goes in as "Category | Subcategory"', () async {
      final coffee = await db.expenseDao.createCategory(title: 'Coffee', icon: 'c', color: 1, parentId: food);
      final id = await db.expenseDao.addExpense(
          amount: 90, baseAmount: 90, categoryId: coffee, date: DateTime(2026, 12, 12));
      ok(await repo.sync());
      expect(parse(tab2026()).itemTagged('$id')!.description, 'Food & Drinks | Coffee');
    });

    test('a foreign-currency expense is written in INR', () async {
      final id = await db.expenseDao.addExpense(
          amount: 10, baseAmount: 835.5, title: 'Netflix', categoryId: bills, currency: Currency.usd, date: DateTime(2026, 12, 3));
      ok(await repo.sync());
      expect(parse(tab2026()).itemTagged('$id')!.amount, 835.5);
    });

    test('an edit on the same day is written in place', () async {
      final id = await addInApp(DateTime(2026, 12, 10), 'Dinner', 300);
      ok(await repo.sync());
      final rows = tab2026().rows.length;

      await db.expenseDao.updateExpenseValues(
          id: id, amount: 350, baseAmount: 350, title: 'Dinner out', categoryId: food, date: DateTime(2026, 12, 10));
      ok(await repo.sync());

      final item = parse(tab2026()).itemTagged('$id')!;
      expect((item.description, item.amount), ('Dinner out', 350.0));
      expect(tab2026().rows.length, rows);
      expectWellFormed(tab2026());
    });

    test('a date change moves the row, even to another year', () async {
      final id = await addInApp(DateTime(2026, 4, 3), 'Popcorn', 120);
      ok(await repo.sync());

      await db.expenseDao.updateExpenseValues(
          id: id, amount: 120, baseAmount: 120, title: 'Popcorn', categoryId: food, date: DateTime(2025, 12, 31));
      ok(await repo.sync());

      expect(parse(tab2026()).itemTagged('$id'), isNull);
      final moved = parse(sheets.tab('2025 Expenditure')).itemTagged('$id')!;
      expect(moved.date, DateTime(2025, 12, 31));
      expectWellFormed(tab2026());
      expectWellFormed(sheets.tab('2025 Expenditure'));
      expect((await local.allLinks())[id]!.tab, '2025 Expenditure');
    });

    test('a deletion removes the row and renumbers the day', () async {
      final lunchId = int.parse(parse(tab2026()).items.firstWhere((i) => i.rawText == '2. Lunch').tag!);
      await db.expenseDao.deleteExpense(lunchId);

      final report = ok<SyncReport>(await repo.sync());

      expect(report.deletedInSheet, 1);
      expect(parse(tab2026()).monthBlock(1)!.days.first.items.map((i) => i.rawText), ['1. Donations', '2. Dinner']);
      expectWellFormed(tab2026());
      expect((await local.allLinks()).containsKey(lunchId), isFalse);
    });

    test('an expense in a year without a tab creates the tab from the latest one', () async {
      final id = await addInApp(DateTime(2027, 1, 1), 'New year', 500);
      ok(await repo.sync());

      final tab2027 = sheets.tab('2027 Expenditure');
      expect(tab2027.rows[0], tab2026().rows[0], reason: 'same header');
      expect(parse(tab2027).itemTagged('$id')!.rawText, '1. New year');
      expectWellFormed(tab2027);
    });

    test('a failed write keeps the change queued; the retry does not duplicate', () async {
      final id = await addInApp(DateTime(2026, 12, 11), 'Juice', 60);
      sheets.failNextApply = true;
      expect((await repo.sync()).isFailure, isTrue);
      expect(await local.countPending(), 1);
      expect((ok<SheetSyncStatus>(await repo.getStatus())).lastError, contains('network dropped'));

      ok(await repo.sync());

      expect(parse(tab2026()).items.where((i) => i.tag == '$id'), hasLength(1));
      expect(await local.countPending(), 0);
      expect((ok<SheetSyncStatus>(await repo.getStatus())).lastError, isNull);
    });
  });

  group('sheet -> app', () {
    setUp(() => connectAndImport({'gym': bills}));

    int idOf(String rawText) => int.parse(parse(tab2026()).items.firstWhere((i) => i.rawText == rawText).tag!);

    test('an amount or description edited in the sheet updates the app', () async {
      final id = idOf('3. Dinner');
      final row = parse(tab2026()).itemTagged('$id')!.row;
      tab2026().rows[row][2] = '3. Dinner with friends';
      tab2026().rows[row][3] = 480;

      final report = ok<SyncReport>(await repo.sync());

      expect(report.updatedFromSheet, 1);
      final e = await expenseRow(id);
      expect((e['title'], e['base_amount'], e['amount']), ('Dinner with friends', 480.0, 480.0));
      expect(await local.countPending(), 0, reason: 'not echoed back to the sheet');
      expect(ok<SyncReport>(await repo.sync()).changes, 0, reason: 'stable afterwards');
    });

    test('a category typed in column F re-files the expense, creating it if new', () async {
      final dinner = idOf('3. Dinner');
      final lunch = idOf('2. Lunch');
      final t = tab2026();
      t.rows[parse(t).itemTagged('$dinner')!.row][ExpenditureParser.colCategory] = 'travel'; // existing, any case
      t.rows[parse(t).itemTagged('$lunch')!.row][ExpenditureParser.colCategory] = 'Food & Drinks > Office lunch';

      ok<SyncReport>(await repo.sync());

      expect((await expenseRow(dinner))['category_id'], travel);
      final officeLunch = (await db.expenseDao.getAllCategories()).singleWhere((c) => c.title == 'Office lunch');
      expect(officeLunch.parentId, food, reason: 'created under the named parent');
      expect((await expenseRow(lunch))['category_id'], officeLunch.id);
      expect(ok<SyncReport>(await repo.sync()).changes, 0, reason: 'stable afterwards');
    });

    test('a category changed in the app is written to column F', () async {
      final id = idOf('3. Dinner');
      final e = await db.expenseDao.getExpenseById(id);
      await db.expenseDao.updateExpenseValues(
          id: id, amount: e!.amount, baseAmount: e.baseAmount, title: e.title, categoryId: travel, date: e.date);

      final report = ok<SyncReport>(await repo.sync());

      expect(report.writtenToSheet, 1);
      expect(parse(tab2026()).itemTagged('$id')!.category, 'Travel');
      expect(parse(tab2026()).itemTagged('$id')!.rawText, '3. Dinner', reason: 'nothing else touched');
    });

    test('a row typed into the sheet becomes an expense, filed by the saved rule', () async {
      final t = tab2026();
      final day = parse(t).monthBlock(4)!.days.single;
      t.apply([
        InsertRows(t.sheetId, day.end),
        SetValues(t.sheetId, day.end, 2, [
          ['2. Gym', 1500],
        ]),
      ]);

      final report = ok<SyncReport>(await repo.sync());

      expect(report.addedFromSheet, 1);
      final gym = (await db.customSelect("SELECT * FROM expenses WHERE title = 'Gym'").getSingle()).data;
      expect(gym['category_id'], bills);
      expect(parse(tab2026()).items.firstWhere((i) => i.description == 'Gym').tag, '${gym['id']}');
      expect(ok<SyncReport>(await repo.sync()).changes, 0);
    });

    test('an unknown description goes to Uncategorized', () async {
      final t = tab2026();
      final day = parse(t).monthBlock(4)!.days.single;
      t.apply([
        InsertRows(t.sheetId, day.end),
        SetValues(t.sheetId, day.end, 2, [
          ['2. Zxqv', 5],
        ]),
      ]);
      ok(await repo.sync());
      final row = (await db.customSelect("SELECT category_id FROM expenses WHERE title = 'Zxqv'").getSingle()).data;
      final category = await db.customSelect('SELECT title FROM categories WHERE id = ?',
          variables: [Variable(row['category_id'] as int)]).getSingle();
      expect(category.data['title'], 'Uncategorized');
    });

    test('a row deleted in the sheet deletes the expense', () async {
      final id = idOf('1. Movie');
      final t = tab2026();
      t.apply([DeleteRows(t.sheetId, parse(t).itemTagged('$id')!.row, parse(t).itemTagged('$id')!.row + 1)]);

      final report = ok<SyncReport>(await repo.sync());

      expect(report.deletedFromSheet, 1);
      expect(await db.expenseDao.getExpenseById(id), isNull);
      expect(await local.countPending(), 0);
    });

    test('a row emptied in the sheet counts as deleted and loses its tag', () async {
      final id = idOf('2. Lunch');
      final row = parse(tab2026()).itemTagged('$id')!.row;
      tab2026().rows[row][2] = null;
      tab2026().rows[row][3] = null;

      ok(await repo.sync());

      expect(await db.expenseDao.getExpenseById(id), isNull);
      expect(tab2026().rowTags.containsValue('$id'), isFalse);
    });

    test('a row the app cannot read is reported, never guessed', () async {
      final report = ok<SyncReport>(await repo.sync());
      expect(report.skipped.single, contains('not a single day'));
      expect((ok<SheetSyncStatus>(await repo.getStatus())).skippedRows, report.skipped);
    });
  });

  group('conflicts', () {
    setUp(() => connectAndImport());

    test('edited on both sides: the app wins, the sheet version is kept', () async {
      final item = parse(tab2026()).items.firstWhere((i) => i.rawText == '1. Dinner');
      final id = int.parse(item.tag!);
      tab2026().rows[item.row][3] = 999; // sheet edit
      await db.expenseDao.updateExpenseValues( // app edit
          id: id, amount: 250, baseAmount: 250, title: 'Dinner', categoryId: food, date: DateTime(2026, 1, 2));

      final report = ok<SyncReport>(await repo.sync());

      expect(report.conflicts, 1);
      expect(parse(tab2026()).itemTagged('$id')!.amount, 250);
      final conflict = ok<List<SheetConflictEntry>>(await repo.conflicts()).single;
      expect(conflict.sheetVersion, contains('999'));
      expect(conflict.appVersion, contains('250'));

      ok(await repo.useSheetVersion(conflict.id));
      ok(await repo.sync());
      expect((await expenseRow(id))['base_amount'], 999.0);
      expect(parse(tab2026()).itemTagged('$id')!.amount, 999);
      expect(ok<List<SheetConflictEntry>>(await repo.conflicts()), isEmpty);
    });

    test('deleted in the sheet but edited in the app: the row comes back', () async {
      final item = parse(tab2026()).items.firstWhere((i) => i.rawText == '1. Movie');
      final id = int.parse(item.tag!);
      final t = tab2026();
      t.apply([DeleteRows(t.sheetId, item.row, item.row + 1)]);
      await db.expenseDao.updateExpenseValues(
          id: id, amount: 300, baseAmount: 300, title: 'Movie', categoryId: food, date: DateTime(2026, 4, 3));

      final report = ok<SyncReport>(await repo.sync());

      expect(report.conflicts, 1);
      expect(parse(tab2026()).itemTagged('$id')!.amount, 300);
      expect(ok<List<SheetConflictEntry>>(await repo.conflicts()).single.sheetVersion, isNull);
    });
  });

  group('scan scope', () {
    setUp(() => connectAndImport());

    test('old-year edits wait for a full scan; untouched tabs are not read', () async {
      final old = sheets.tab('2025 Expenditure');
      final item = parse(old).items.first;
      old.rows[item.row][3] = 111;
      final reads = sheets.tabReads;

      ok(await repo.sync());
      expect(sheets.tabReads - reads, 1, reason: 'only the 2026 tab');
      expect((await expenseRow(int.parse(item.tag!)))['base_amount'], 100.0);

      ok(await repo.sync(fullScan: true));
      expect((await expenseRow(int.parse(item.tag!)))['base_amount'], 111.0);
    });

    test('a row moved to another tab is followed, not deleted', () async {
      final item = parse(tab2026()).items.firstWhere((i) => i.rawText == '1. Movie');
      final id = int.parse(item.tag!);
      // Simulate the tag moving with a row into the 2025 tab.
      tab2026().rowTags.remove(item.row);
      sheets.tab('2025 Expenditure').rowTags[3] = '$id';

      ok(await repo.sync());

      expect(await db.expenseDao.getExpenseById(id), isNotNull);
      expect((await local.allLinks())[id]!.tab, '2025 Expenditure');
    });
  });

  group('with the Drive backup', () {
    test('restoring data from Drive does not queue it for the sheet', () async {
      await connectAndImport();
      await BackupLocalDataSource(db).applyChanges([
        BackupRowChange(table: 'expenses', key: '999', row: {
          'id': 999, 'title': 'From Drive', 'amount': 5.0, 'base_amount': 5.0,
          'date': DateTime(2026, 12, 1).millisecondsSinceEpoch ~/ 1000, 'category_id': food, 'currency': 'inr',
        }),
      ]);
      expect(await local.countPending(), 0);
    });

    test('links and category rules are backed up; per-device sync state is not', () async {
      await connectAndImport({'lunch': food});
      final tracked = (await BackupLocalDataSource(db).readPendingChanges()).rows.map((r) => r.table).toSet();
      expect(tracked, containsAll(['sheet_links', 'category_rules']));
      final kvKeys = (await BackupLocalDataSource(db).readPendingChanges())
          .rows.where((r) => r.table == 'key_value_store').map((r) => r.key);
      expect(kvKeys, contains('sheet.spreadsheetId'));
      expect(kvKeys.where((k) => k.startsWith('device.')), isEmpty);
    });
  });

  test('a phone another phone has replaced does not touch the sheet', () async {
    await connectAndImport();
    await addInApp(DateTime(2026, 12, 2), 'From the old phone', 10);
    final batches = sheets.batches;
    final replaced = SheetSyncRepositoryImpl(local: local, gateway: sheets, clock: () => now, mayWrite: () async => false);

    final result = await replaced.sync();

    expect(result.failureOrNull?.message, contains('another phone'));
    expect(sheets.batches, batches);
  });

  group('before the app sheet exists', () {
    test("a fix adds the expense without writing to the user's sheet; the copy then has it in place", () async {
      ok(await repo.connect(sheetUrl));
      ok(await repo.runImport(categoryByDescription: const {}));
      final trip = ok<List<UnreadableSheetRow>>(await repo.rows()).singleWhere((r) => r.rawText == '1. Trip');

      ok(await repo.fix(trip, RowFix(date: DateTime(2026, 2, 10), description: 'Trip', amount: 5000, categoryId: travel)));

      expect(sheets.originalBatches, 0);
      expect(ok<List<UnreadableSheetRow>>(await repo.rows()).where((r) => r.rawText == '1. Trip'), isEmpty);

      ok(await repo.createAppSheet());

      final copy = parse(tab2026());
      expect(copy.items.where((i) => !i.readable && i.rawText == '1. Trip'), isEmpty, reason: 'bad row removed');
      final fixed = copy.items.singleWhere((i) => i.readable && i.description == 'Trip');
      expect((fixed.date, fixed.amount, fixed.category), (DateTime(2026, 2, 10), 5000.0, 'Travel'));
      expectWellFormed(tab2026());
      expect(sheets.originalTab('2026 Expenditure').rows.any((r) => r[2] == '1. Trip'), isTrue, reason: 'original keeps it');
    });

    test('a new phone without a backup adopts both sheets and gets the expenses back from the app sheet', () async {
      await connectAndImport();
      final appId = sheets.created.keys.single;
      final rowsBefore = tab2026().rows.length;

      // Another phone: empty database, ids that will not match the tags.
      await db.close();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      local = SheetSyncLocalDataSource(db);
      await db.expenseDao.createCategory(title: 'Placeholder', icon: 'x', color: 1);
      repo = SheetSyncRepositoryImpl(local: local, gateway: sheets, clock: () => now);

      ok(await repo.adoptSheets(
        importSpreadsheetId: 'original', importTitle: 'Expenditure', appSpreadsheetId: appId, appTitle: 'Copy'));
      ok<SyncReport>(await repo.sync(fullScan: true));

      expect(await db.customSelect('SELECT id FROM expenses').get(), hasLength(13));
      expect(tab2026().rows.length, rowsBefore, reason: 'no rows added: the existing ones were adopted');
      final movie = (await db.customSelect("SELECT category_id FROM expenses WHERE title = 'Movie'").getSingle());
      final lunches = await db.customSelect("SELECT DISTINCT category_id FROM expenses WHERE title = 'Lunch'").get();
      final byId = {for (final c in await db.expenseDao.getAllCategories()) c.id: c.title};
      expect(byId[lunches.single.data['category_id']], 'Food & Drinks', reason: 'category taken from column F');
      expect(byId[movie.data['category_id']], 'Uncategorized');
      expect(ok<SyncReport>(await repo.sync(fullScan: true)).changes, 0);
    });

    test('a setup from before the app sheet becomes the import sheet; sync pauses until the app sheet exists', () async {
      // What an older version left: the linked sheet synced directly.
      await db.keyValueStoreDao.setValue(AppDatabase.sheetIdKey, 'legacy-id');
      await db.keyValueStoreDao.setValue('sheet.title', 'Expenditure');
      await db.keyValueStoreDao.setValue('sheet.imported', true);
      final e = await addInApp(DateTime(2026, 1, 1), 'Old', 1);
      await local.upsertLink(e, tab: '2026 Expenditure', fingerprint: 'x');

      final status = ok<SheetSyncStatus>(await repo.getStatus());

      expect(status.spreadsheetTitle, 'Expenditure');
      expect(status.imported, isTrue);
      expect(status.hasAppSheet, isFalse);
      expect(await local.allLinks(), isEmpty);
      expect(ok<SyncReport>(await repo.sync()).ran, isFalse);
      await addInApp(DateTime(2026, 1, 2), 'New', 1);
      expect(await local.countPending(), 0, reason: 'nothing queued for the original');
    });
  });

  group('unreadable rows', () {
    UnreadableSheetRow trip(List<UnreadableSheetRow> rows) => rows.singleWhere((r) => r.rawText == '1. Trip');

    test('are listed with their month and day', () async {
      await connectAndImport();

      final row = trip(ok(await repo.rows()));

      expect(row.tab, '2026 Expenditure');
      expect(row.monthLabel, 'February');
      expect(row.dayLabel, '10th - 12th February');
      expect(row.amount, 5000);
      expect(row.problem, contains('not a single day'));
      expect(row.isTotalLine, isFalse);
    });

    test('a fix adds the expense, writes it in its day, and removes the old row', () async {
      await connectAndImport();
      final row = trip(ok(await repo.rows()));
      Future<int> count() async => (await db.customSelect('SELECT COUNT(*) AS n FROM expenses').getSingle()).data['n'] as int;
      final before = await count();

      ok(await repo.fix(row, RowFix(date: DateTime(2026, 2, 10), description: 'Trip', amount: 5000, categoryId: travel)));

      final tab = tab2026();
      expectWellFormed(tab);
      final parsed = const ExpenditureParser().parse(tab);
      expect(parsed.items.where((i) => !i.readable && i.rawText == '1. Trip'), isEmpty, reason: 'old row gone');
      final added = parsed.items.singleWhere((i) => i.readable && i.description == 'Trip');
      expect(added.date, DateTime(2026, 2, 10));
      expect(added.amount, 5000);

      final id = int.parse(added.tag!);
      expect((await expenseRow(id))['category_id'], travel);
      expect(await count(), before + 1);
      expect((await local.allLinks())[id]?.confirmed, isTrue);
      expect(await local.countPending(), 0, reason: 'written by the fix itself, nothing left to send');
      expect(ok<List<UnreadableSheetRow>>(await repo.rows()).where((r) => r.rawText == '1. Trip'), isEmpty);
      expect(ok<SyncReport>(await repo.sync()).changes, 0);
    });

    test('a fix for a row that changed in the sheet writes nothing', () async {
      await connectAndImport();
      final row = trip(ok(await repo.rows()));
      final batches = sheets.batches;

      final stale = UnreadableSheetRow(
        tab: row.tab, gridRow: row.gridRow, year: row.year, monthLabel: row.monthLabel, month: row.month,
        dayLabel: row.dayLabel, rawText: '1. Something else', description: 'Something else', amount: row.amount,
        problem: row.problem, isTotalLine: false,
      );
      final result =
          await repo.fix(stale, RowFix(date: DateTime(2026, 2, 10), description: 'Trip', amount: 5000, categoryId: travel));

      expect(result.failureOrNull?.message, contains('changed in the sheet'));
      expect(sheets.batches, batches);
    });

    test('a fix needs a category', () async {
      await connectAndImport();
      final row = trip(ok(await repo.rows()));
      final result =
          await repo.fix(row, RowFix(date: DateTime(2026, 2, 10), description: 'Trip', amount: 5000, categoryId: null));
      expect(result.failureOrNull?.message, contains('category'));
    });

    test('an ignored row is no longer listed or reported, and the sheet is untouched', () async {
      await connectAndImport();
      final row = trip(ok(await repo.rows()));
      final batches = sheets.batches;

      ok(await repo.ignore(row));

      expect(ok<List<UnreadableSheetRow>>(await repo.rows()).where((r) => r.rawText == '1. Trip'), isEmpty);
      expect(sheets.batches, batches);
      expect(ok<SyncReport>(await repo.sync(fullScan: true)).skipped, isEmpty);
    });
  });

  test('disconnecting forgets the sheet and stops queueing', () async {
    await connectAndImport();
    ok(await repo.disconnect());
    await addInApp(DateTime(2026, 12, 12), 'After', 1);
    expect(await local.countPending(), 0);
    expect(await local.allLinks(), isEmpty);
    expect((ok<SheetSyncStatus>(await repo.getStatus())).isLinked, isFalse);
  });
}
