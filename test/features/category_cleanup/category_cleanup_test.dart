import 'package:drift/native.dart';
import 'package:expense_tracker/core/ai/local_llm.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/category_cleanup/data/assistant/cleanup_assistant_impl.dart';
import 'package:expense_tracker/features/category_cleanup/data/datasources/category_cleanup_local_data_source.dart';
import 'package:expense_tracker/features/category_cleanup/data/repositories/category_cleanup_repository_impl.dart';
import 'package:expense_tracker/features/category_cleanup/domain/entities/cleanup_entities.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers prompts from a script, and records them.
class _ScriptedLlm implements LocalLlm {
  _ScriptedLlm(this.answers);

  final List<String> answers;
  final prompts = <String>[];

  @override
  String get name => 'Test';

  @override
  String get downloadSize => '0';

  @override
  Future<bool> isInstalled() async => true;

  @override
  ResultVoid install({required void Function(int percent) onProgress}) async => const Success(null);

  @override
  ResultFuture<String> generate({required String system, required String prompt}) async {
    prompts.add(prompt);
    return Success(answers.removeAt(0));
  }

  @override
  Future<void> release() async {}
}

void main() {
  late AppDatabase db;
  late CategoryCleanupRepositoryImpl repo;
  late int food, snacks, foodDup, travel, uncategorized;

  T ok<T>(dynamic result) {
    expect(result.failureOrNull?.message, isNull);
    return result.dataOrNull as T;
  }

  Future<int> add(String title, int category, [double amount = 10]) => db.expenseDao.addExpense(
      amount: amount, baseAmount: amount, title: title, categoryId: category, currency: Currency.inr, date: DateTime(2026, 1, 1));

  Future<int?> categoryOf(int expenseId) async => (await db.expenseDao.getExpenseById(expenseId))?.categoryId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = CategoryCleanupRepositoryImpl(CategoryCleanupLocalDataSource(db));
    food = await db.expenseDao.createCategory(title: 'Food & Drinks', icon: 'restaurant', color: 1);
    snacks = await db.expenseDao.createCategory(title: 'Snacks', icon: 'cookie', color: 1, parentId: food);
    foodDup = await db.expenseDao.createCategory(title: 'Food', icon: 'restaurant', color: 2);
    travel = await db.expenseDao.createCategory(title: 'Travel', icon: 'car', color: 3);
    uncategorized = await db.expenseDao.createCategory(title: 'Uncategorized', icon: 'more', color: 4);
  });

  tearDown(() => db.close());

  group('categories and descriptions', () {
    test('count and total what is filed directly under each category', () async {
      await add('Lunch', food, 100);
      await add('Chips', snacks, 20);
      await add('Chips', snacks, 30);

      final byId = {for (final c in ok<List<CleanupCategory>>(await repo.categories())) c.id: c};

      expect(byId[food]!.expenseCount, 1);
      expect(byId[snacks]!.expenseCount, 2);
      expect(byId[snacks]!.totalAmount, 50);
      expect(byId[snacks]!.parentId, food);
      expect(byId[travel]!.expenseCount, 0);
    });

    test('group descriptions case- and space-insensitively, per category', () async {
      await add('Snacks', uncategorized);
      await add(' snacks ', uncategorized);
      await add('Snacks', food);

      final usage = ok<List<DescriptionUsage>>(await repo.descriptions());

      final inUncategorized = usage.singleWhere((u) => u.categoryId == uncategorized);
      expect(inUncategorized.key, 'snacks');
      expect(inUncategorized.count, 2);
      expect(usage.where((u) => u.key == 'snacks'), hasLength(2));
    });
  });

  group('merge', () {
    test('moves expenses, subcategories and sheet rules, then removes the source', () async {
      final lunch = await add('Lunch', foodDup);
      final cakes = await db.expenseDao.createCategory(title: 'Cakes', icon: 'cake', color: 2, parentId: foodDup);
      final cake = await add('Cake', cakes);
      await db.into(db.categoryRules).insert(CategoryRulesCompanion.insert(pattern: 'lunch', categoryId: foodDup));

      ok(await repo.merge(fromIds: [foodDup], intoId: food));

      expect(await categoryOf(lunch), food);
      expect(await categoryOf(cake), cakes);
      final all = {for (final c in await db.expenseDao.getAllCategories()) c.id: c};
      expect(all.containsKey(foodDup), isFalse);
      expect(all[cakes]!.parentId, food, reason: 'subcategory moved under the target');
      expect((await db.select(db.categoryRules).getSingle()).categoryId, food);
    });

    test('merges a subcategory into its same-named twin', () async {
      final otherSnacks = await db.expenseDao.createCategory(title: 'snacks', icon: 'cookie', color: 2, parentId: foodDup);
      final chips = await add('Chips', otherSnacks);

      ok(await repo.merge(fromIds: [foodDup], intoId: food));

      expect(await categoryOf(chips), snacks);
      expect((await db.expenseDao.getAllCategories()).where((c) => c.id == otherSnacks), isEmpty);
    });

    test('refuses to merge a category into its own subcategory', () async {
      final result = await repo.merge(fromIds: [food], intoId: snacks);
      expect(result.failureOrNull?.message, contains('belongs to a category being merged'));
      expect((await db.expenseDao.getAllCategories()).any((c) => c.id == food), isTrue);
    });
  });

  group('move and rename', () {
    test('a category can become a subcategory, and back', () async {
      ok(await repo.move(travel, parentId: food));
      expect((await db.expenseDao.getAllCategories()).singleWhere((c) => c.id == travel).parentId, food);

      ok(await repo.move(travel, parentId: null));
      expect((await db.expenseDao.getAllCategories()).singleWhere((c) => c.id == travel).parentId, isNull);
    });

    test('no third level: not under a subcategory, and not with subcategories of its own', () async {
      expect((await repo.move(travel, parentId: snacks)).failureOrNull?.message, contains('itself a subcategory'));
      expect((await repo.move(food, parentId: travel)).failureOrNull?.message, contains('subcategories of its own'));
    });

    test('rename trims, and refuses an empty name', () async {
      ok(await repo.rename(travel, '  Transport '));
      expect((await db.expenseDao.getAllCategories()).singleWhere((c) => c.id == travel).title, 'Transport');
      expect((await repo.rename(travel, '   ')).isFailure, isTrue);
    });
  });

  test('reassign moves only that description, and saves it as a sheet rule', () async {
    final a = await add('Snacks', uncategorized);
    final b = await add('SNACKS', uncategorized);
    final other = await add('Taxi', uncategorized);

    ok(await repo.reassign([
      CategoryAssignment(key: 'snacks', example: 'Snacks', fromCategoryId: uncategorized, toCategoryId: snacks, count: 2),
    ]));

    expect(await categoryOf(a), snacks);
    expect(await categoryOf(b), snacks);
    expect(await categoryOf(other), uncategorized);
    expect((await db.select(db.categoryRules).getSingle()).categoryId, snacks);
  });

  group('assistant', () {
    late List<CleanupCategory> categories;

    setUp(() async => categories = ok(await repo.categories()));

    test('merge suggestions keep only real ids and never a merge into its own subcategory', () async {
      final llm = _ScriptedLlm([
        'Sure! ```json\n[{"from":[$foodDup],"into":$food,"reason":"same thing"},'
            '{"from":[999],"into":$travel,"reason":"made up"},'
            '{"from":[$food],"into":$snacks,"reason":"wrong way"}]\n```',
      ]);

      final suggestions = ok<List<MergeSuggestion>>(await CleanupAssistantImpl(llm).suggestMerges(categories, const []));

      expect(suggestions, hasLength(1));
      expect(suggestions.single.fromIds, [foodDup]);
      expect(suggestions.single.intoId, food);
    });

    test('category suggestions skip unknown ids, out-of-range numbers and no-ops', () async {
      final usage = [
        DescriptionUsage(key: 'snacks', example: 'Snacks', categoryId: uncategorized, count: 5, totalAmount: 50),
        DescriptionUsage(key: 'cab', example: 'Cab', categoryId: uncategorized, count: 2, totalAmount: 20),
        DescriptionUsage(key: 'lunch', example: 'Lunch', categoryId: food, count: 1, totalAmount: 10),
      ];
      final llm = _ScriptedLlm(['[{"n":1,"category":$snacks},{"n":2,"category":12345},{"n":3,"category":$food},{"n":9,"category":$travel}]']);

      final result = ok<List<CategoryAssignment>>(await CleanupAssistantImpl(llm).suggestCategories(usage, categories));

      expect(result.single.key, 'snacks');
      expect(result.single.toCategoryId, snacks);
      expect(result.single.count, 5);
    });

    test('a long list is asked in batches', () async {
      final usage = [
        for (var i = 0; i < CleanupAssistantImpl.batchSize + 3; i++)
          DescriptionUsage(key: 'd$i', example: 'D$i', categoryId: uncategorized, count: 1, totalAmount: 1),
      ];
      final llm = _ScriptedLlm(['[]', '[]']);

      ok(await CleanupAssistantImpl(llm).suggestCategories(usage, categories));

      expect(llm.prompts, hasLength(2));
    });

    UnreadableSheetRow row({String day = '25th - 29th July', String text = '2. Flight Tickets', double? amount = 9000, bool total = false}) =>
        UnreadableSheetRow(
          tab: '2024 Expenditure', gridRow: 352, year: 2024, monthLabel: 'July', month: 7, dayLabel: day,
          rawText: text, description: text.replaceFirst(RegExp(r'^\d+\.\s*'), ''), amount: amount,
          problem: 'Date "$day" is not a single day', isTotalLine: total,
        );

    test('row fixes: a good answer becomes a fix; a guessed year or a total does not', () async {
      final llm = _ScriptedLlm([
        '{"action":"import","date":"2024-07-25","description":"Flight Tickets","amount":9000,"category":$travel,"reason":"first day of trip"}',
        '{"action":"import","date":"2019-07-25","description":"Flight Tickets","amount":9000,"category":$travel}',
      ]);

      final result = ok<List<RowFixSuggestion>>(await CleanupAssistantImpl(llm).suggestRowFixes(
        [row(), row(), row(text: 'Total 2024 Expenses', total: true)],
        categories,
      ));

      expect(result[0].fix?.date, DateTime(2024, 7, 25));
      expect(result[0].fix?.categoryId, travel);
      expect(result[1].fix, isNull, reason: 'date outside the tab year');
      expect(result[2].fix, isNull);
      expect(llm.prompts, hasLength(2), reason: 'total lines are not sent to the model');
    });

    test('row fixes: an unknown category is left for the user to pick', () async {
      final llm = _ScriptedLlm(['{"action":"import","date":"2024-07-25","description":"Flights","amount":9000,"category":777}']);

      final result = ok<List<RowFixSuggestion>>(await CleanupAssistantImpl(llm).suggestRowFixes([row()], categories));

      expect(result.single.fix?.categoryId, isNull);
      expect(result.single.fix?.description, 'Flights');
    });
  });
}
