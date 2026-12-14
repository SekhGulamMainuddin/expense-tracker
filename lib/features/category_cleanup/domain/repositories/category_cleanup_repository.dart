import 'package:expense_tracker/core/error/result.dart';

import '../entities/cleanup_entities.dart';

/// Reorganising categories after an import: merge, move, rename, and
/// re-file whole description groups.
abstract interface class CategoryCleanupRepository {
  ResultFuture<List<CleanupCategory>> categories();

  ResultFuture<List<DescriptionUsage>> descriptions();

  /// Moves every expense (and subcategory) of [fromIds] into [intoId] and
  /// removes [fromIds]. Subcategories with the same name are merged too.
  /// Sheet rules that pointed at [fromIds] follow.
  ResultVoid merge({required List<int> fromIds, required int intoId});

  /// Puts [id] under [parentId], or makes it a category of its own when
  /// [parentId] is null. A category that has subcategories cannot go under
  /// another one (only two levels exist).
  ResultVoid move(int id, {required int? parentId});

  ResultVoid rename(int id, String title);

  /// Re-files every expense in [assignments], and remembers each choice as a
  /// sheet rule so new sheet rows with that description follow it.
  ResultVoid reassign(List<CategoryAssignment> assignments);
}

/// The on-device AI's suggestions. Suggestions only: nothing is changed
/// until the user applies them.
abstract interface class CleanupAssistant {
  ResultFuture<List<MergeSuggestion>> suggestMerges(List<CleanupCategory> categories, List<DescriptionUsage> usage);

  /// Better categories for [usage] (typically what sits in Uncategorized).
  /// Unchanged ones are left out.
  ResultFuture<List<CategoryAssignment>> suggestCategories(
    List<DescriptionUsage> usage,
    List<CleanupCategory> categories,
  );

  ResultFuture<List<RowFixSuggestion>> suggestRowFixes(
    List<UnreadableSheetRow> rows,
    List<CleanupCategory> categories,
  );
}

/// The sheet rows the importer could not read.
abstract interface class UnreadableRowsRepository {
  /// Rows not yet fixed or ignored.
  ResultFuture<List<UnreadableSheetRow>> rows();

  /// Adds [fix] as an expense, writes it into the sheet in the normal layout
  /// (its day, numbered, with totals), then removes [row].
  ResultVoid fix(UnreadableSheetRow row, RowFix fix);

  /// Stops listing [row]. The sheet is not touched.
  ResultVoid ignore(UnreadableSheetRow row);
}
