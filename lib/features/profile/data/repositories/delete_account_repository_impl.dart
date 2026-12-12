import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/profile/data/datasources/delete_account_local_data_source.dart';
import 'package:expense_tracker/features/profile/domain/repositories/delete_account_repository.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';

final class DeleteAccountRepositoryImpl implements DeleteAccountRepository {
  DeleteAccountRepositoryImpl(
    this._localDataSource,
    this._backupRepository,
    this._authRepository,
    this._interestNotifier, {
    Future<void> Function()? resetServices,
  }) : _resetServices = resetServices ?? resetServiceLocator;

  final DeleteAccountLocalDataSource _localDataSource;
  final BackupRepository _backupRepository;
  final AuthRepository _authRepository;
  final InterestNotifier _interestNotifier;

  /// Closes every cubit and the database, then rebuilds the locator.
  /// Injectable so tests do not need Firebase.
  final Future<void> Function() _resetServices;

  @override
  ResultVoid deleteAccount() async {
    try {
      // Best effort only: snapshot, deltas, manifest and any legacy copy.
      // Local cleanup still continues if Drive is unreachable.
      await _backupRepository.deleteRemoteBackup();

      // Reminders are scheduled with the OS, outside the database, so wiping
      // the database alone would leave them firing daily for a quarter that
      // no longer exists. Best effort, like the Drive cleanup.
      try {
        await _interestNotifier.replaceAll(const []);
      } catch (_) {}

      // Close cubits + DB, then delete the file, then rebuild the locator.
      await _resetServices();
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
