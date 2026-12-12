import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase;
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/profile/presentation/cubit/profile_state.dart';

import '../../../auth/domain/auth_repository.dart';

class ProfileCubit extends Cubit<ProfileState> {
  ProfileCubit(this._authRepository, this._backupRepository)
      : super(ProfileInitial());

  final AuthRepository _authRepository;
  final BackupRepository _backupRepository;

  Future<void> checkDriveStatus() async {
    emit(ProfileLoading());
    final isGranted = await _authRepository.isDrivePermissionGranted();
    final user = firebase.FirebaseAuth.instance.currentUser;

    emit(
      ProfileLoaded(
        isDriveConnected: isGranted,
        name: user?.displayName ?? 'User',
        email: user?.email ?? '',
        profileImageUrl: user?.photoURL ?? '',
      ),
    );
  }

  Future<void> connectDrive() async {
    if (state is! ProfileLoaded) return;
    final currentState = state as ProfileLoaded;

    emit(ProfileLoading());
    final result = await _authRepository.requestDrivePermission();

    await result.fold(
          (_) async {
            final email = _authRepository.currentUserEmail;
            if (email != null) {
              await _backupRepository.enableAutoBackup(accountEmail: email);
            }
            emit(currentState.copyWith(isDriveConnected: true));
          },
          (failure) async => emit(ProfileFailure(failure.message)),
    );
  }

  Future<void> signOut() async {
    emit(ProfileLoading());
    // Stop the background job first: it must not back up after sign-out.
    await _backupRepository.disableAutoBackup();
    final result = await _authRepository.signOut();

    result.fold(
          (_) => emit(ProfileInitial()),
          (failure) => emit(ProfileFailure(failure.message)),
    );
  }
}
