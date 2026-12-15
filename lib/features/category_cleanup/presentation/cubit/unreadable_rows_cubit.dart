import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../../domain/repositories/category_cleanup_repository.dart';

/// The sheet rows that could not be imported, each with an editable draft
/// of what it should become.
class RowsData {
  RowsData({required this.rows, required this.drafts, required this.reasons, required this.categories});

  final List<UnreadableSheetRow> rows;

  /// By [UnreadableSheetRow.identity]. Prefilled from the row itself, then
  /// from the AI if asked; the user edits it before fixing.
  final Map<String, RowFix> drafts;

  /// The AI's note per row, when it was asked.
  final Map<String, String> reasons;
  final List<CleanupCategory> categories;

  RowsData copyWith({List<UnreadableSheetRow>? rows, Map<String, RowFix>? drafts, Map<String, String>? reasons}) =>
      RowsData(
        rows: rows ?? this.rows,
        drafts: drafts ?? this.drafts,
        reasons: reasons ?? this.reasons,
        categories: categories,
      );
}

sealed class UnreadableRowsState {}

final class RowsLoading extends UnreadableRowsState {}

final class RowsLoadFailed extends UnreadableRowsState {
  RowsLoadFailed(this.message);

  final String message;
}

sealed class RowsLoaded extends UnreadableRowsState {
  RowsLoaded(this.data);

  final RowsData data;
}

final class RowsIdle extends RowsLoaded {
  RowsIdle(super.data);
}

final class RowsWorking extends RowsLoaded {
  RowsWorking(super.data, this.label);

  final String label;
}

final class RowsNotice extends RowsLoaded {
  RowsNotice(super.data, this.message);

  final String message;
}

final class RowsFailed extends RowsLoaded {
  RowsFailed(super.data, this.message);

  final String message;
}

class UnreadableRowsCubit extends Cubit<UnreadableRowsState> {
  UnreadableRowsCubit(this._rows, this._categories, this._assistant) : super(RowsLoading());

  final UnreadableRowsRepository _rows;
  final CategoryCleanupRepository _categories;
  final CleanupAssistant _assistant;

  RowsData? get _data => switch (state) { RowsLoaded(:final data) => data, _ => null };

  bool get _busy => state is RowsWorking;

  Future<void> load() async {
    final rows = await _rows.rows();
    final categories = await _categories.categories();
    if (isClosed) return;
    final failure = rows.failureOrNull ?? categories.failureOrNull;
    if (failure != null) {
      emit(RowsLoadFailed(failure.message));
      return;
    }
    final list = rows.dataOrNull!;
    final previous = _data;
    emit(RowsIdle(RowsData(
      rows: list,
      drafts: {for (final r in list) r.identity: previous?.drafts[r.identity] ?? draftOf(r)},
      reasons: previous?.reasons ?? const {},
      categories: categories.dataOrNull!,
    )));
  }

  /// A starting point without any AI: the row's own text and amount, and
  /// the first day it mentions ("25th - 29th July" -> 25 July).
  static RowFix draftOf(UnreadableSheetRow row) {
    // A day number on its own ("25th", "25 - 29"): not digits inside a
    // longer number such as a total typed into the date cell.
    final day = int.tryParse(RegExp(r'(?<!\d)(\d{1,2})(?!\d)').firstMatch(row.dayLabel)?.group(1) ?? '');
    final month = row.month ?? 1;
    final candidate = DateTime(row.year, month, day ?? 1);
    return RowFix(
      date: candidate.month == month ? candidate : DateTime(row.year, month, 1),
      description: row.description,
      amount: row.amount ?? 0,
      categoryId: null,
    );
  }

  void edit(UnreadableSheetRow row, RowFix draft) {
    final data = _data;
    if (data == null || _busy) return;
    emit(RowsIdle(data.copyWith(drafts: {...data.drafts, row.identity: draft})));
  }

  Future<void> suggest() async {
    final data = _data;
    if (data == null || _busy || data.rows.isEmpty) return;
    emit(RowsWorking(data, 'cleanup.ai_thinking'));
    final result = await _assistant.suggestRowFixes(data.rows, data.categories);
    if (isClosed) return;
    result.fold(
      (suggestions) {
        final drafts = {...data.drafts};
        final reasons = {...data.reasons};
        for (final s in suggestions) {
          if (s.fix case final fix?) drafts[s.row.identity] = fix;
          if (s.reason.isNotEmpty) reasons[s.row.identity] = s.reason;
        }
        emit(RowsIdle(data.copyWith(drafts: drafts, reasons: reasons)));
      },
      (failure) => emit(RowsFailed(data, failure.message)),
    );
  }

  Future<void> fix(UnreadableSheetRow row) async {
    final data = _data;
    final draft = data?.drafts[row.identity];
    if (data == null || draft == null || _busy) return;
    emit(RowsWorking(data, 'cleanup.applying'));
    final result = await _rows.fix(row, draft);
    if (isClosed) return;
    result.fold(
      (_) => emit(RowsNotice(data.copyWith(rows: _without(data.rows, row)), 'cleanup.fixed')),
      (failure) => emit(RowsFailed(data, failure.message)),
    );
  }

  Future<void> ignore(UnreadableSheetRow row) async {
    final data = _data;
    if (data == null || _busy) return;
    final result = await _rows.ignore(row);
    if (isClosed) return;
    result.fold(
      (_) => emit(RowsNotice(data.copyWith(rows: _without(data.rows, row)), 'cleanup.ignored')),
      (failure) => emit(RowsFailed(data, failure.message)),
    );
  }

  static List<UnreadableSheetRow> _without(List<UnreadableSheetRow> rows, UnreadableSheetRow row) =>
      rows.where((r) => r.identity != row.identity).toList();
}
