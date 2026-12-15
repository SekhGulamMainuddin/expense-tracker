import 'package:drift/native.dart';
import 'package:expense_tracker/core/ai/local_llm.dart';
import 'package:expense_tracker/core/ai/on_device_ai_cubit.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/account/domain/repositories/account_repository.dart';
import 'package:expense_tracker/features/category_cleanup/data/assistant/cleanup_assistant_impl.dart';
import 'package:expense_tracker/features/category_cleanup/data/datasources/category_cleanup_local_data_source.dart';
import 'package:expense_tracker/features/category_cleanup/data/repositories/category_cleanup_repository_impl.dart';
import 'package:expense_tracker/features/category_cleanup/domain/entities/cleanup_entities.dart';
import 'package:expense_tracker/features/category_cleanup/domain/repositories/category_cleanup_repository.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/cubit/app_sheet_cubit.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/cubit/category_cleanup_cubit.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/cubit/category_cleanup_state.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/cubit/unreadable_rows_cubit.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:flutter_test/flutter_test.dart';

class _Llm implements LocalLlm {
  _Llm({this.installed = false, this.answers = const []});

  bool installed;
  bool failInstall = false;
  final List<String> answers;
  var _next = 0;
  int calls = 0;

  @override
  String get name => 'Gemma 4 E2B';

  @override
  String get downloadSize => '2.6 GB';

  @override
  Future<bool> isInstalled() async => installed;

  @override
  ResultVoid install({required void Function(int percent) onProgress}) async {
    onProgress(40);
    onProgress(100);
    if (failInstall) return Error(const ServerFailure('no space'));
    installed = true;
    return const Success(null);
  }

  @override
  ResultFuture<String> generate({required String system, required String prompt}) async {
    calls++;
    return Success(answers[_next++]);
  }

  @override
  Future<void> release() async {}
}

class _SheetStatus implements SheetSyncRepository {
  _SheetStatus(this.status);

  SheetSyncStatus status;
  int creates = 0;
  bool failCreate = false;

  @override
  ResultFuture<SheetSyncStatus> getStatus() async => Success(status);

  @override
  ResultFuture<String> createAppSheet() async {
    creates++;
    if (failCreate) return Error(const ServerFailure('quota'));
    return const Success('Expenditure (Expense Tracker)');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Account implements AccountRepository {
  int publishes = 0;

  @override
  ResultVoid publishIfChanged() async {
    publishes++;
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Rows implements UnreadableRowsRepository {
  _Rows(this.list);

  final List<UnreadableSheetRow> list;
  final fixed = <(UnreadableSheetRow, RowFix)>[];
  final ignored = <UnreadableSheetRow>[];

  @override
  ResultFuture<List<UnreadableSheetRow>> rows() async => Success(List.of(list));

  @override
  ResultVoid fix(UnreadableSheetRow row, RowFix fix) async {
    fixed.add((row, fix));
    return const Success(null);
  }

  @override
  ResultVoid ignore(UnreadableSheetRow row) async {
    ignored.add(row);
    return const Success(null);
  }
}

SheetSyncStatus _status({bool linked = true, bool imported = true, String? app}) => SheetSyncStatus(
      spreadsheetTitle: linked ? 'Expenditure' : null,
      appSheetTitle: app,
      imported: imported,
      lastSyncAt: null,
      lastError: null,
      pendingChanges: 0,
      conflicts: 0,
      skippedRows: const [],
    );

UnreadableSheetRow _row({String day = '25th - 29th July', String text = '2. Flight Tickets', double? amount = 9000, int? month = 7}) =>
    UnreadableSheetRow(
      tab: '2024 Expenditure', gridRow: 352, year: 2024, monthLabel: 'July', month: month, dayLabel: day,
      rawText: text, description: text.replaceFirst(RegExp(r'^\d+\.\s*'), ''), amount: amount,
      problem: 'Date "$day" is not a single day', isTotalLine: false,
    );

void main() {
  group('on-device AI', () {
    test('not installed: offered, never downloaded on its own', () async {
      final llm = _Llm();
      final cubit = OnDeviceAiCubit(llm);

      await cubit.load();

      expect(cubit.state, isA<AiNotInstalled>().having((s) => s.downloadSize, 'size', '2.6 GB'));
      expect(llm.installed, isFalse);
    });

    test('download reports progress, then is ready', () async {
      final cubit = OnDeviceAiCubit(_Llm());
      final seen = <OnDeviceAiState>[];
      cubit.stream.listen(seen.add);

      await cubit.download();
      await Future<void>.delayed(Duration.zero);

      expect(seen.whereType<AiDownloading>().map((s) => s.percent), containsAllInOrder([0, 40, 100]));
      expect(cubit.state, isA<AiReady>());
    });

    test('a failed download can be retried or dismissed', () async {
      final llm = _Llm()..failInstall = true;
      final cubit = OnDeviceAiCubit(llm);

      await cubit.download();
      expect(cubit.state, isA<AiDownloadFailed>().having((s) => s.message, 'message', contains('no space')));

      cubit.dismiss();
      expect(cubit.state, isA<AiDismissed>());
      await cubit.load();
      expect(cubit.state, isA<AiDismissed>(), reason: '"Not now" holds for the session');
    });

    test('an installed model is ready straight away, even after "Not now"', () async {
      final cubit = OnDeviceAiCubit(_Llm(installed: true));
      await cubit.load();
      expect(cubit.state, isA<AiReady>());
    });
  });

  group('clean-up', () {
    late AppDatabase db;
    late int food, foodDup, uncategorized;

    Future<int> add(String title, int category) => db.expenseDao.addExpense(
        amount: 10, baseAmount: 10, title: title, categoryId: category, currency: Currency.inr, date: DateTime(2026, 1, 1));

    CategoryCleanupCubit cubitWith(_Llm llm) {
      final repo = CategoryCleanupRepositoryImpl(CategoryCleanupLocalDataSource(db));
      return CategoryCleanupCubit(repo, CleanupAssistantImpl(llm));
    }

    CleanupData data(CategoryCleanupCubit c) => (c.state as CleanupLoaded).data;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      food = await db.expenseDao.createCategory(title: 'Food & Drinks', icon: 'r', color: 1);
      foodDup = await db.expenseDao.createCategory(title: 'Food', icon: 'r', color: 1);
      uncategorized = await db.expenseDao.createCategory(title: 'Uncategorized', icon: 'm', color: 2);
    });

    tearDown(() => db.close());

    test('manual changes apply and the lists refresh, without any AI', () async {
      final llm = _Llm();
      final cubit = cubitWith(llm);
      final snack = await add('Snacks', uncategorized);
      await cubit.load();

      await cubit.merge(fromIds: [foodDup], intoId: food);
      expect(cubit.state, isA<CleanupNotice>().having((s) => s.message, 'message', 'cleanup.merged'));
      expect(data(cubit).categories.any((c) => c.id == foodDup), isFalse);

      final usage = data(cubit).descriptions.singleWhere((u) => u.key == 'snacks');
      await cubit.refile(usage, food);
      expect((await db.expenseDao.getExpenseById(snack))!.categoryId, food);
      expect(llm.calls, 0);
    });

    test('a failed change says why and keeps the screen usable', () async {
      final cubit = cubitWith(_Llm());
      await cubit.load();

      await cubit.rename(food, '   ');

      expect(cubit.state, isA<CleanupFailed>());
      expect(data(cubit).categories, isNotEmpty);
    });

    test('AI merges are only suggested; ticked ones are applied, unticked ones are not', () async {
      final drinks = await db.expenseDao.createCategory(title: 'Drink', icon: 'd', color: 3);
      final llm = _Llm(answers: [
        '[{"from":[$foodDup],"into":$food,"reason":"same"},{"from":[$drinks],"into":$food,"reason":"close"}]',
      ]);
      final cubit = cubitWith(llm);
      await cubit.load();

      await cubit.suggestMerges();
      expect(data(cubit).merges, hasLength(2));
      expect(data(cubit).acceptedMerges, {0, 1}, reason: 'ticked by default');
      expect((await db.expenseDao.getAllCategories()).length, 4, reason: 'nothing changed yet');

      cubit.toggleMerge(1);
      await cubit.applyMerges();

      final left = {for (final c in await db.expenseDao.getAllCategories()) c.id};
      expect(left.contains(foodDup), isFalse);
      expect(left.contains(drinks), isTrue, reason: 'unticked');
      expect(data(cubit).merges, isNull, reason: 'suggestions done');
    });

    test('AI categories are asked for Uncategorized only, never suggesting Uncategorized itself', () async {
      await add('Snacks', uncategorized);
      await add('Lunch', food);
      final llm = _Llm(answers: ['[{"n":1,"category":$food}]']);
      final cubit = cubitWith(llm);
      await cubit.load();

      await cubit.suggestCategories(onlyUncategorized: true);

      expect(data(cubit).assignments!.single.key, 'snacks');
      await cubit.applyAssignments();
      final snacks = await db.customSelect("SELECT category_id FROM expenses WHERE title = 'Snacks'").getSingle();
      expect(snacks.data['category_id'], food);
    });

    test('dismissed suggestions change nothing', () async {
      final llm = _Llm(answers: ['[{"from":[$foodDup],"into":$food,"reason":"same"}]']);
      final cubit = cubitWith(llm);
      await cubit.load();
      await cubit.suggestMerges();

      cubit.dismissMerges();

      expect(data(cubit).merges, isNull);
      expect((await db.expenseDao.getAllCategories()).any((c) => c.id == foodDup), isTrue);
    });
  });

  group('sheet rows', () {
    late _Rows rows;
    late UnreadableRowsCubit cubit;

    setUp(() {
      rows = _Rows([_row(), _row(day: 'August Total Expenses - 31481', text: 'Money Sent To Home', amount: 31481, month: 8)]);
      final categories = _StaticCategories([
        const CleanupCategory(id: 7, title: 'Travel', parentId: null, icon: 'c', color: 1, expenseCount: 0, totalAmount: 0),
      ]);
      cubit = UnreadableRowsCubit(rows, categories, CleanupAssistantImpl(_Llm(answers: [
        '{"action":"import","date":"2024-07-25","description":"Flights","amount":9000,"category":7,"reason":"trip start"}',
        '{"action":"skip","reason":"note in the date cell"}',
      ])));
    });

    test('drafts start from the row itself, without AI: first day of a range, its amount', () async {
      await cubit.load();

      final drafts = (cubit.state as RowsLoaded).data.drafts;
      final flight = drafts[_row().identity]!;
      expect(flight.date, DateTime(2024, 7, 25));
      expect(flight.amount, 9000);
      expect(flight.categoryId, isNull, reason: 'the user picks one');
      expect(drafts.values.last.date, DateTime(2024, 8, 1), reason: 'no day in the cell: first of the month');
    });

    test('AI fills drafts in, with its reasons, and leaves rows it would skip as they were', () async {
      await cubit.load();
      await cubit.suggest();

      final data = (cubit.state as RowsLoaded).data;
      expect(data.drafts[_row().identity]!.description, 'Flights');
      expect(data.drafts[_row().identity]!.categoryId, 7);
      expect(data.reasons[_row().identity], 'trip start');
      expect(data.reasons[rows.list.last.identity], 'note in the date cell');
      expect(data.drafts[rows.list.last.identity]!.description, 'Money Sent To Home');
    });

    test('an edited draft is what gets fixed; fixed and ignored rows leave the list', () async {
      await cubit.load();
      final flight = _row();
      cubit.edit(flight, (cubit.state as RowsLoaded).data.drafts[flight.identity]!.copyWith(categoryId: 7, amount: 9100));

      await cubit.fix(flight);
      await cubit.ignore(rows.list.last);

      expect(rows.fixed.single.$2.amount, 9100);
      expect(rows.fixed.single.$2.categoryId, 7);
      expect(rows.ignored.single.rawText, 'Money Sent To Home');
      expect((cubit.state as RowsLoaded).data.rows, isEmpty);
    });
  });

  group('create my app sheet', () {
    test('offered only for an imported sheet without an app sheet', () async {
      for (final (status, offered) in [
        (_status(linked: false), false),
        (_status(imported: false), false),
        (_status(app: 'Copy'), false),
        (_status(), true),
      ]) {
        final cubit = AppSheetCubit(_SheetStatus(status), _Account());
        await cubit.load();
        expect(cubit.state is AppSheetCanCreate, offered);
      }
    });

    test('creates once, then publishes both sheets to the account', () async {
      final sheets = _SheetStatus(_status());
      final account = _Account();
      final cubit = AppSheetCubit(sheets, account);
      await cubit.load();

      await cubit.create();
      await cubit.create();

      expect(cubit.state, isA<AppSheetCreated>().having((s) => s.title, 'title', 'Expenditure (Expense Tracker)'));
      expect(sheets.creates, 1);
      expect(account.publishes, 1);
    });

    test('a failure can be retried', () async {
      final sheets = _SheetStatus(_status())..failCreate = true;
      final cubit = AppSheetCubit(sheets, _Account());
      await cubit.load();

      await cubit.create();
      expect(cubit.state, isA<AppSheetFailed>());

      sheets.failCreate = false;
      await cubit.create();
      expect(cubit.state, isA<AppSheetCreated>());
    });
  });
}

class _StaticCategories implements CategoryCleanupRepository {
  _StaticCategories(this.list);

  final List<CleanupCategory> list;

  @override
  ResultFuture<List<CleanupCategory>> categories() async => Success(list);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
