import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../../domain/repositories/category_cleanup_repository.dart';
import 'category_cleanup_state.dart';

class CategoryCleanupCubit extends Cubit<CategoryCleanupState> {
  CategoryCleanupCubit(this._repository, this._assistant) : super(CleanupLoading());

  final CategoryCleanupRepository _repository;
  final CleanupAssistant _assistant;

  /// Descriptions sent to the AI at most: the most used ones matter most,
  /// and each batch takes a while on a phone.
  static const maxDescriptionsForAi = 100;

  static const uncategorizedTitle = SheetSyncLocalDataSource.uncategorizedTitle;

  CleanupData? get _data => switch (state) { CleanupLoaded(:final data) => data, _ => null };

  bool get _busy => state is CleanupWorking;

  Future<void> load() async {
    final fresh = await _read(_data);
    if (isClosed) return;
    fresh.fold((data) => emit(CleanupIdle(data)), (failure) => emit(CleanupLoadFailed(failure.message)));
  }

  /// Categories and descriptions as they are now; suggestions that no
  /// longer apply (a category in them is gone) are dropped.
  ResultFuture<CleanupData> _read(CleanupData? previous) async {
    final categories = await _repository.categories();
    final descriptions = await _repository.descriptions();
    if (categories case Error(:final failure)) return Error(failure);
    if (descriptions case Error(:final failure)) return Error(failure);
    final ids = {for (final c in categories.dataOrNull!) c.id};
    final merges = previous?.merges
        ?.where((m) => ids.contains(m.intoId) && m.fromIds.every(ids.contains))
        .toList();
    final assignments = previous?.assignments
        ?.where((a) => ids.contains(a.toCategoryId) && ids.contains(a.fromCategoryId))
        .toList();
    return Success(CleanupData(
      categories: categories.dataOrNull!,
      descriptions: descriptions.dataOrNull!,
      merges: merges,
      acceptedMerges: {for (var i = 0; i < (merges?.length ?? 0); i++) i},
      assignments: assignments,
      acceptedAssignments: {for (var i = 0; i < (assignments?.length ?? 0); i++) i},
    ));
  }

  Future<void> rename(int id, String title) => _apply(() => _repository.rename(id, title), 'cleanup.renamed');

  Future<void> move(int id, {required int? parentId}) =>
      _apply(() => _repository.move(id, parentId: parentId), 'cleanup.moved');

  Future<void> merge({required List<int> fromIds, required int intoId}) =>
      _apply(() => _repository.merge(fromIds: fromIds, intoId: intoId), 'cleanup.merged');

  Future<void> refile(DescriptionUsage usage, int toCategoryId) {
    if (usage.categoryId == toCategoryId) return Future.value();
    final assignment = CategoryAssignment(
      key: usage.key,
      example: usage.example,
      fromCategoryId: usage.categoryId,
      toCategoryId: toCategoryId,
      count: usage.count,
    );
    return _apply(() => _repository.reassign([assignment]), 'cleanup.refiled', {'count': '${usage.count}'});
  }

  // ---- AI --------------------------------------------------------------------

  Future<void> suggestMerges() async {
    final data = _data;
    if (data == null || _busy) return;
    emit(CleanupWorking(data, 'cleanup.ai_thinking'));
    final result = await _assistant.suggestMerges(data.categories, data.descriptions);
    if (isClosed) return;
    result.fold(
      (merges) => emit(CleanupIdle(data.copyWith(
        merges: () => merges,
        acceptedMerges: {for (var i = 0; i < merges.length; i++) i},
      ))),
      (failure) => emit(CleanupFailed(data, failure.message)),
    );
  }

  /// For what sits in Uncategorized when [onlyUncategorized], else for the
  /// most used descriptions overall.
  Future<void> suggestCategories({required bool onlyUncategorized}) async {
    final data = _data;
    if (data == null || _busy) return;
    final uncategorized = data.categories.where((c) => c.title == uncategorizedTitle).map((c) => c.id).toSet();
    final usage = data.descriptions
        .where((u) => !onlyUncategorized || uncategorized.contains(u.categoryId))
        .take(maxDescriptionsForAi)
        .toList();
    // Uncategorized itself is never a better home.
    final targets = data.categories.where((c) => !uncategorized.contains(c.id)).toList();
    emit(CleanupWorking(data, 'cleanup.ai_thinking'));
    final result = await _assistant.suggestCategories(usage, targets);
    if (isClosed) return;
    result.fold(
      (assignments) => emit(CleanupIdle(data.copyWith(
        assignments: () => assignments,
        acceptedAssignments: {for (var i = 0; i < assignments.length; i++) i},
      ))),
      (failure) => emit(CleanupFailed(data, failure.message)),
    );
  }

  void toggleMerge(int index) {
    final data = _data;
    if (data == null || _busy) return;
    emit(CleanupIdle(data.copyWith(acceptedMerges: _toggled(data.acceptedMerges, index))));
  }

  void toggleAssignment(int index) {
    final data = _data;
    if (data == null || _busy) return;
    emit(CleanupIdle(data.copyWith(acceptedAssignments: _toggled(data.acceptedAssignments, index))));
  }

  void dismissMerges() {
    final data = _data;
    if (data != null && !_busy) emit(CleanupIdle(data.copyWith(merges: () => null, acceptedMerges: {})));
  }

  void dismissAssignments() {
    final data = _data;
    if (data != null && !_busy) emit(CleanupIdle(data.copyWith(assignments: () => null, acceptedAssignments: {})));
  }

  Future<void> applyMerges() async {
    final data = _data;
    final merges = data?.merges;
    if (data == null || merges == null) return;
    final chosen = [for (final i in data.acceptedMerges) merges[i]];
    final cleared = data.copyWith(merges: () => null, acceptedMerges: {});
    emit(CleanupIdle(cleared));
    await _apply(() async {
      for (final m in chosen) {
        final result = await _repository.merge(fromIds: m.fromIds, intoId: m.intoId);
        if (result.isFailure) return result;
      }
      return const Success(null);
    }, 'cleanup.merged');
  }

  Future<void> applyAssignments() async {
    final data = _data;
    final assignments = data?.assignments;
    if (data == null || assignments == null) return;
    final chosen = [for (final i in data.acceptedAssignments) assignments[i]];
    final count = chosen.fold<int>(0, (n, a) => n + a.count);
    emit(CleanupIdle(data.copyWith(assignments: () => null, acceptedAssignments: {})));
    await _apply(() => _repository.reassign(chosen), 'cleanup.refiled', {'count': '$count'});
  }

  // ---------------------------------------------------------------------------

  Future<void> _apply(ResultVoid Function() change, String notice, [Map<String, String> namedArgs = const {}]) async {
    final data = _data;
    if (data == null || _busy) return;
    emit(CleanupWorking(data, 'cleanup.applying'));
    final result = await change();
    final fresh = await _read(data);
    if (isClosed) return;
    final current = fresh.dataOrNull ?? data;
    result.fold(
      (_) => emit(CleanupNotice(current, notice, namedArgs: namedArgs)),
      (failure) => emit(CleanupFailed(current, failure.message)),
    );
  }

  static Set<int> _toggled(Set<int> set, int index) =>
      set.contains(index) ? ({...set}..remove(index)) : {...set, index};
}
