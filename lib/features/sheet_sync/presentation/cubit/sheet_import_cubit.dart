import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

sealed class SheetImportState {}

final class SheetImportLoading extends SheetImportState {}

final class SheetImportReady extends SheetImportState {
  SheetImportReady(this.preview, this.choices, this.fallbackCategoryId);

  final ImportPreview preview;

  /// Description key -> chosen category.
  final Map<String, int> choices;

  /// For descriptions without a choice; `null` means "Uncategorized".
  final int? fallbackCategoryId;
}

final class SheetImportRunning extends SheetImportState {}

final class SheetImportDone extends SheetImportState {
  SheetImportDone(this.count);

  final int count;
}

final class SheetImportFailed extends SheetImportState {
  SheetImportFailed(this.message);

  final String message;
}

class SheetImportCubit extends Cubit<SheetImportState> {
  SheetImportCubit(this._repository) : super(SheetImportLoading());

  final SheetSyncRepository _repository;

  Future<void> load() async {
    emit(SheetImportLoading());
    final result = await _repository.previewImport();
    if (isClosed) return;
    result.fold(
      (preview) => emit(SheetImportReady(preview, {
        for (final g in preview.groups)
          if (g.suggestedCategoryId != null) g.key: g.suggestedCategoryId!,
      }, null)),
      (failure) => emit(SheetImportFailed(failure.message)),
    );
  }

  void choose(String key, int? categoryId) {
    final s = state;
    if (s is! SheetImportReady) return;
    final choices = Map.of(s.choices);
    if (categoryId == null) {
      choices.remove(key);
    } else {
      choices[key] = categoryId;
    }
    emit(SheetImportReady(s.preview, choices, s.fallbackCategoryId));
  }

  void chooseFallback(int? categoryId) {
    final s = state;
    if (s is! SheetImportReady) return;
    emit(SheetImportReady(s.preview, s.choices, categoryId));
  }

  Future<void> runImport() async {
    final s = state;
    if (s is! SheetImportReady) return;
    emit(SheetImportRunning());
    final result = await _repository.runImport(
      categoryByDescription: s.choices,
      fallbackCategoryId: s.fallbackCategoryId,
    );
    if (isClosed) return;
    result.fold((count) => emit(SheetImportDone(count)), (failure) => emit(SheetImportFailed(failure.message)));
  }
}
