import '../../domain/entities/cleanup_entities.dart';

/// Everything the categories and descriptions tabs show.
class CleanupData {
  CleanupData({
    required this.categories,
    required this.descriptions,
    this.merges,
    this.acceptedMerges = const {},
    this.assignments,
    this.acceptedAssignments = const {},
  });

  final List<CleanupCategory> categories;
  final List<DescriptionUsage> descriptions;

  /// The AI's merge suggestions, null until asked for.
  final List<MergeSuggestion>? merges;

  /// Indexes into [merges] the user keeps ticked.
  final Set<int> acceptedMerges;

  final List<CategoryAssignment>? assignments;
  final Set<int> acceptedAssignments;

  Map<int, CleanupCategory> get byId => {for (final c in categories) c.id: c};

  List<CleanupCategory> get topLevel => categories.where((c) => c.isTopLevel).toList();

  List<CleanupCategory> childrenOf(int id) => categories.where((c) => c.parentId == id).toList();

  String pathOf(int id) {
    final c = byId[id];
    if (c == null) return '?';
    final parent = c.parentId == null ? null : byId[c.parentId];
    return parent == null ? c.title : '${parent.title} › ${c.title}';
  }

  CleanupData copyWith({
    List<CleanupCategory>? categories,
    List<DescriptionUsage>? descriptions,
    List<MergeSuggestion>? Function()? merges,
    Set<int>? acceptedMerges,
    List<CategoryAssignment>? Function()? assignments,
    Set<int>? acceptedAssignments,
  }) =>
      CleanupData(
        categories: categories ?? this.categories,
        descriptions: descriptions ?? this.descriptions,
        merges: merges == null ? this.merges : merges(),
        acceptedMerges: acceptedMerges ?? this.acceptedMerges,
        assignments: assignments == null ? this.assignments : assignments(),
        acceptedAssignments: acceptedAssignments ?? this.acceptedAssignments,
      );
}

sealed class CategoryCleanupState {}

final class CleanupLoading extends CategoryCleanupState {}

final class CleanupLoadFailed extends CategoryCleanupState {
  CleanupLoadFailed(this.message);

  final String message;
}

sealed class CleanupLoaded extends CategoryCleanupState {
  CleanupLoaded(this.data);

  final CleanupData data;
}

final class CleanupIdle extends CleanupLoaded {
  CleanupIdle(super.data);
}

/// Applying a change, or waiting for the AI ([label] says which).
final class CleanupWorking extends CleanupLoaded {
  CleanupWorking(super.data, this.label);

  final String label;
}

/// Shown once as a message; the data is current.
final class CleanupNotice extends CleanupLoaded {
  CleanupNotice(super.data, this.message, {this.namedArgs = const {}});

  final String message;
  final Map<String, String> namedArgs;
}

final class CleanupFailed extends CleanupLoaded {
  CleanupFailed(super.data, this.message);

  final String message;
}
