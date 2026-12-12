import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/profile/data/datasources/delete_account_local_data_source.dart';
import 'package:expense_tracker/features/profile/domain/repositories/delete_account_repository.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';

final class DeleteAccountRepositoryImpl implements DeleteAccountRepository {
  DeleteAccountRepositoryImpl(
    this._localDataSource,
    this._backupRepository,
    this._authRepository,
  );

  final DeleteAccountLocalDataSource _localDataSource;
  final BackupRepository _backupRepository;
  final AuthRepository _authRepository;

  @override
  ResultVoid deleteAccount() async {
    try {
      // Best effort only: snapshot, deltas, manifest and any legacy copy.
      // Local cleanup still continues if Drive is unreachable.
      await _backupRepository.deleteRemoteBackup();

      // Close cubits + DB, then delete the file, then rebuild the locator.
      await resetServiceLocator();
      await _localDataSource.deleteLocalDatabaseFile();

      final signOutResult = await _authRepository.signOut();
      return signOutResult.fold(
        (_) => const Success(null),
        (failure) => Error(failure),
      );
    } catch (e) {
      return Error(DatabaseFailure(e.toString()));
    }
  }
}
