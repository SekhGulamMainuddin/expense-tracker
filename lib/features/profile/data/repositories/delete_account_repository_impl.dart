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
    Future<void> Function()? tearDownServices,
    Future<void> Function()? startServices,
  })  : _tearDownServices = tearDownServices ?? tearDownServiceLocator,
        _startServices = startServices ?? startServiceLocator;

  final DeleteAccountLocalDataSource _localDataSource;
  final BackupRepository _backupRepository;
  final AuthRepository _authRepository;
  final InterestNotifier _interestNotifier;

  /// Close every cubit and the database / rebuild the locator. Injectable
  /// so tests do not need Firebase.
  final Future<void> Function() _tearDownServices;
  final Future<void> Function() _startServices;

  @override
  ResultVoid deleteAccount() async {
    try {
      // Best effort only: snapshot, deltas, manifest and any legacy copy.
      // Local cleanup still continues if Drive is unreachable.
      await _backupRepository.deleteRemoteBackup();

      return await wipeThisDevice();
    } catch (e) {
      return Error(DatabaseFailure(e.toString()));
    }
  }

  @override
  ResultVoid wipeThisDevice() async {
    try {
      // The background job must not run against what is about to go.
      try {
        await _backupRepository.disableAutoBackup();
      } catch (_) {}

      // Reminders are scheduled with the OS, outside the database, so wiping
      // the database alone would leave them firing daily for a quarter that
      // no longer exists. Best effort, like the Drive cleanup.
      try {
        await _interestNotifier.replaceAll(const []);
      } catch (_) {}

      // Close every connection, delete the file, and only then rebuild: the
      // rebuilt services open the database straight away, and a connection
      // opened before the delete would keep writing to the deleted file.
      await _tearDownServices();
      await _localDataSource.deleteLocalDatabaseFile();
      await _startServices();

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
