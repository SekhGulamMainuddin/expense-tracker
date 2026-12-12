import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/features/auth/presentation/cubit/login_state.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';

import '../../domain/auth_repository.dart';

class LoginCubit extends Cubit<LoginState> {
  LoginCubit(this._authRepository, this._backupRepository) : super(LoginInitial());

  final AuthRepository _authRepository;
  final BackupRepository _backupRepository;

  Future<void> signInWithGoogle() async {
    emit(LoginLoading());

    final result = await _authRepository.signInWithGoogle();

    await result.fold(
      (_) async {
        final isGranted = await _authRepository.isDrivePermissionGranted();
        if (!isGranted) {
          final requestResult = await _authRepository.requestDrivePermission();
          await requestResult.fold(
            (_) async => _restoreBackup(),
            (failure) async {
              await _authRepository.signOut();
              emit(LoginFailure('Google Drive permission is required for backup.'));
            },
          );
        } else {
          await _restoreBackup();
        }
      },
      (failure) async => emit(LoginFailure(failure.message)),
    );
  }

  Future<void> _restoreBackup() async {
    emit(LoginSyncing());
    // Before the restore, so a restored database inherits the account and
    // the background job can back it up.
    final email = _authRepository.currentUserEmail;
    if (email != null) {
      await _backupRepository.enableAutoBackup(accountEmail: email);
    }

    // Downloads only what this device is missing: nothing on a re-login to
    // an up-to-date phone, the snapshot plus deltas on a new one.
    final result = await _backupRepository.restore();

    await result.fold(
      (outcome) async {
        if (outcome is RestoreNeedsReload) {
          await swapInRestoredDatabase(outcome.stagedFilePath);
        }
        emit(LoginSuccess());
      },
      (_) async {
        // Even if download fails (e.g., no connection), let the user log in.
        emit(LoginSuccess());
      },
    );
  }
}
