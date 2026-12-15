import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/features/account/data/device_gate.dart';
import 'package:expense_tracker/features/account/domain/repositories/account_repository.dart';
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

    // Downloads only what this device is missing: nothing on a re-login to
    // an up-to-date phone, the snapshot plus deltas on a new one. Errors
    // (e.g. no connection) still let the user in.
    final result = await _backupRepository.restore();
    final outcome = result.dataOrNull;
    if (outcome is RestoreNeedsReload) {
      await swapInRestoredDatabase(outcome.stagedFilePath);
    }

    // This phone becomes the account's only active one; any other phone
    // signs itself out when it next checks. If there is no network now, the
    // claim is retried before this phone ever compares itself with the
    // manifest (which would still name the old phone).
    await getIt<AccountRepository>().claimThisDevice();
    getIt<DeviceGate>().markActive();

    // Only after the restore, against the database that is now live (a swap
    // replaces every singleton, this cubit's repository included). Scheduled
    // earlier, the job could run on a new phone's still-empty database, see
    // a backup from "another phone", and replace it with an empty snapshot.
    final email = _authRepository.currentUserEmail;
    if (email != null) {
      await getIt<BackupRepository>().enableAutoBackup(accountEmail: email);
    }
    emit(LoginSuccess());
  }
}
