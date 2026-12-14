import 'package:drift/drift.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/sheet_text.dart';

import '../../domain/entities/cleanup_entities.dart';

/// All category clean-up SQL. Every change runs in one transaction, so a
/// merge never leaves expenses pointing at a removed category.
///
/// Changing an expense's category queues it for the Google Sheet like any
/// edit; the sheet only shows the description and amount, so the next sync
/// sees nothing to rewrite unless the expense has no title (then the sheet
/// shows "Category | Subcategory", which does change).
class CategoryCleanupLocalDataSource {
  CategoryCleanupLocalDataSource(this._db);

  final AppDatabase _db;

  Future<List<CleanupCategory>> categories() async {
    final rows = await _db.customSelect(
      'SELECT c.id, c.title, c.parent_id, c.icon, c.color, '
      'COUNT(e.id) AS n, COALESCE(SUM(e.base_amount), 0) AS total '
      'FROM categories c LEFT JOIN expenses e ON e.category_id = c.id '
      'GROUP BY c.id ORDER BY c.title COLLATE NOCASE',
      readsFrom: {_db.categories, _db.expenses},
    ).get();
    return [
      for (final r in rows)
        CleanupCategory(
          id: r.read<int>('id'),
          title: r.read<String>('title'),
          parentId: r.readNullable<int>('parent_id'),
          icon: r.read<String>('icon'),
          color: r.read<int>('color'),
          expenseCount: r.read<int>('n'),
          totalAmount: r.read<double>('total'),
        ),
    ];
  }

  Future<List<DescriptionUsage>> descriptions() async {
    final rows = await _db.customSelect(
      'SELECT title, category_id, base_amount FROM expenses',
      readsFrom: {_db.expenses},
    ).get();
    final groups = <(String, int), ({String example, int count, double total})>{};
    for (final r in rows) {
      final title = r.readNullable<String>('title')?.trim() ?? '';
      if (title.isEmpty) continue; // Shown by category, not by description.
      final key = (SheetText.normalize(title), r.read<int>('category_id'));
      final g = groups[key];
      groups[key] = (
        example: g?.example ?? title,
        count: (g?.count ?? 0) + 1,
        total: (g?.total ?? 0) + r.read<double>('base_amount'),
      );
    }
    return [
      for (final MapEntry(key: (key, categoryId), value: g) in groups.entries)
        DescriptionUsage(key: key, example: g.example, categoryId: categoryId, count: g.count, totalAmount: g.total),
    ]..sort((a, b) => b.count.compareTo(a.count));
  }

  Future<void> merge({required List<int> fromIds, required int intoId}) => _db.transaction(() async {
        final all = {for (final c in await _db.select(_db.categories).get()) c.id: c};
        final into = all[intoId];
        if (into == null) throw StateError('That category no longer exists.');
        final sources = fromIds.where((id) => id != intoId).toSet();
        if (into.parentId != null && sources.contains(into.parentId)) {
          throw StateError('"${into.title}" belongs to a category being merged. Merge into another one.');
        }
        for (final id in sources) {
          if (all[id] == null) continue;
          // Subcategories come along: merged with a same-named one, else moved
          // under the target. Under a subcategory they cannot stay a level
          // deeper, so they are merged into it.
          for (final child in all.values.where((c) => c.parentId == id)) {
            if (into.parentId != null) {
              await _mergeOne(child.id, intoId);
              continue;
            }
            final twin = all.values
                .where((c) => c.parentId == intoId && SheetText.normalize(c.title) == SheetText.normalize(child.title))
                .firstOrNull;
            if (twin != null) {
              await _mergeOne(child.id, twin.id);
            } else {
              await (_db.update(_db.categories)..where((c) => c.id.equals(child.id)))
                  .write(CategoriesCompanion(parentId: Value(intoId)));
            }
          }
          await _mergeOne(id, intoId);
        }
      });

  /// Re-files [fromId]'s expenses and rules under [intoId], then deletes it.
  Future<void> _mergeOne(int fromId, int intoId) async {
    await (_db.update(_db.expenses)..where((e) => e.categoryId.equals(fromId)))
        .write(ExpensesCompanion(categoryId: Value(intoId)));
    await (_db.update(_db.categoryRules)..where((r) => r.categoryId.equals(fromId)))
        .write(CategoryRulesCompanion(categoryId: Value(intoId)));
    await (_db.delete(_db.categories)..where((c) => c.id.equals(fromId))).go();
  }

  Future<void> move(int id, {required int? parentId}) => _db.transaction(() async {
        final all = {for (final c in await _db.select(_db.categories).get()) c.id: c};
        if (all[id] == null) throw StateError('That category no longer exists.');
        if (parentId != null) {
          final parent = all[parentId];
          if (parent == null || parentId == id) throw StateError('Pick another category to move it under.');
          if (parent.parentId != null) throw StateError('"${parent.title}" is itself a subcategory.');
          if (all.values.any((c) => c.parentId == id)) {
            throw StateError('It has subcategories of its own. Merge or move them first.');
          }
        }
        await (_db.update(_db.categories)..where((c) => c.id.equals(id)))
            .write(CategoriesCompanion(parentId: Value(parentId)));
      });

  Future<void> rename(int id, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty || trimmed.length > 50) throw StateError('A name needs 1 to 50 characters.');
    await (_db.update(_db.categories)..where((c) => c.id.equals(id))).write(CategoriesCompanion(title: Value(trimmed)));
  }

  Future<void> reassign(List<CategoryAssignment> assignments) => _db.transaction(() async {
        for (final a in assignments) {
          final rows = await (_db.select(_db.expenses)..where((e) => e.categoryId.equals(a.fromCategoryId))).get();
          final ids = [
            for (final e in rows)
              if (SheetText.normalize(e.title ?? '') == a.key) e.id,
          ];
          if (ids.isNotEmpty) {
            await (_db.update(_db.expenses)..where((e) => e.id.isIn(ids)))
                .write(ExpensesCompanion(categoryId: Value(a.toCategoryId)));
          }
          await _db.into(_db.categoryRules).insert(
                CategoryRulesCompanion.insert(pattern: a.key, categoryId: a.toCategoryId),
                mode: InsertMode.insertOrReplace,
              );
        }
      });
}
