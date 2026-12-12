import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_frequency.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'backup_state.dart';

class BackupCubit extends Cubit<BackupState> {
  BackupCubit(this._repository) : super(BackupLoading());

  final BackupRepository _repository;

  BackupStatus? get _status => switch (state) {
        BackupLoaded(:final status) => status,
        _ => null,
      };

  bool get _busy => state is BackupUploading || state is BackupRestoring;

  Future<void> load() async {
    final result = await _repository.getStatus();
    if (isClosed) return;
    result.fold(
      (status) => emit(BackupIdle(status)),
      (failure) => emit(BackupUnavailable(failure.message)),
    );
  }

  Future<void> setFrequency(BackupFrequency frequency) async {
    final status = _status;
    if (status == null || _busy) return;
    final result = await _repository.setFrequency(frequency);
    await result.fold(
      (_) => load(),
      (failure) async => emit(BackupFailed(status, failure.message)),
    );
  }

  Future<void> backUpNow() async {
    final status = _status;
    if (status == null || _busy) return;
    emit(BackupUploading(status));

    final result = await _repository.backUpNow();
    final fresh = await _freshStatus(status);
    if (isClosed) return;
    result.fold(
      (outcome) => emit(switch (outcome) {
        BackupSkipped() => BackupNotice(fresh, 'backup.already_running'),
        BackupUploaded(uploadedBytes: 0) => BackupNotice(fresh, 'backup.nothing_new'),
        BackupUploaded(:final uploadedBytes) => BackupNotice(
            fresh,
            'backup.done',
            namedArgs: {'size': formatBytes(uploadedBytes)},
          ),
      }),
      (failure) => emit(BackupFailed(fresh, failure.message)),
    );
  }

  Future<void> restore() async {
    final status = _status;
    if (status == null || _busy) return;
    emit(BackupRestoring(status));

    final result = await _repository.restore();
    if (isClosed) return;
    switch (result.dataOrNull) {
      case RestoreNeedsReload(:final stagedFilePath):
        try {
          // Remounts the app, which closes this cubit with its screen scope.
          await swapInRestoredDatabase(stagedFilePath);
        } catch (e) {
          if (!isClosed) emit(BackupFailed(status, 'Restore failed: $e'));
        }
        return;
      case RestoreAppliedInPlace(appliedDeltas: 0):
        emit(BackupNotice(await _freshStatus(status), 'backup.already_up_to_date'));
      case RestoreAppliedInPlace(:final downloadedBytes):
        emit(BackupNotice(
          await _freshStatus(status),
          'backup.restored_changes',
          namedArgs: {'size': formatBytes(downloadedBytes)},
        ));
      case RestoreNoBackup():
        emit(BackupFailed(status, 'backup.no_backup_found'));
      case null:
        emit(BackupFailed(status, result.failureOrNull!.message));
    }
  }

  Future<BackupStatus> _freshStatus(BackupStatus fallback) async =>
      (await _repository.getStatus()).dataOrNull ?? fallback;

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
