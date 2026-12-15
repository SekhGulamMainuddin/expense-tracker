import 'package:dio/dio.dart';
import 'package:get_it/get_it.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:expense_tracker/features/auth/data/repositories/auth_repository_impl.dart';

import 'package:expense_tracker/features/auth/presentation/cubit/login_cubit.dart';
import 'package:expense_tracker/features/add_expense/data/datasources/add_expense_local_data_source.dart';
import 'package:expense_tracker/features/add_expense/data/repositories/add_expense_repository_impl.dart';
import 'package:expense_tracker/features/add_expense/domain/repositories/add_expense_repository.dart';
import 'package:expense_tracker/features/home/presentation/cubit/finance_cubit.dart';
import 'package:expense_tracker/features/home/presentation/cubit/category_chart_cubit.dart';
import 'package:expense_tracker/features/home/data/datasources/finance_local_data_source.dart';
import 'package:expense_tracker/features/home/data/repositories/finance_repository_impl.dart';
import 'package:expense_tracker/features/home/domain/repositories/finance_repository.dart';
import 'package:expense_tracker/features/profile/data/datasources/delete_account_local_data_source.dart';
import 'package:expense_tracker/features/profile/data/repositories/delete_account_repository_impl.dart';
import 'package:expense_tracker/features/profile/presentation/cubit/profile_cubit.dart';
import 'package:expense_tracker/features/profile/presentation/cubit/delete_account_cubit.dart';
import 'package:expense_tracker/features/settings/data/datasources/settings_local_data_source.dart';
import 'package:expense_tracker/features/transactions/data/datasources/transaction_local_data_source.dart';
import 'package:expense_tracker/features/transactions/data/repositories/transaction_repository_impl.dart';
import 'package:expense_tracker/features/transactions/domain/repositories/transaction_repository.dart';
import 'package:expense_tracker/features/settings/data/repositories/settings_repository_impl.dart';
import 'package:expense_tracker/features/settings/domain/repositories/settings_repository.dart';
import 'package:expense_tracker/features/settings/presentation/cubit/exchange_rate_cubit.dart';
import 'package:expense_tracker/features/settings/presentation/cubit/settings_cubit.dart';
import 'dart:io';

import 'package:expense_tracker/core/phoenix.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_local_data_source.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_remote_data_source.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_scheduler.dart';
import 'package:expense_tracker/features/backup/data/repositories/backup_repository_impl.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:path_provider/path_provider.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:expense_tracker/features/sheet_sync/data/repositories/sheet_sync_repository_impl.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:expense_tracker/core/ai/gemma_local_llm.dart';
import 'package:expense_tracker/features/account/data/datasources/account_local_data_source.dart';
import 'package:expense_tracker/features/account/data/datasources/account_remote_data_source.dart';
import 'package:expense_tracker/features/account/data/device_gate.dart';
import 'package:expense_tracker/features/account/presentation/device_watch.dart';
import 'package:expense_tracker/features/account/data/device_id_source.dart';
import 'package:expense_tracker/features/account/data/repositories/account_repository_impl.dart';
import 'package:expense_tracker/features/account/domain/repositories/account_repository.dart';
import 'package:expense_tracker/core/ai/local_llm.dart';
import 'package:expense_tracker/core/ai/on_device_ai_cubit.dart';
import 'package:expense_tracker/features/category_cleanup/data/assistant/cleanup_assistant_impl.dart';
import 'package:expense_tracker/features/category_cleanup/data/datasources/category_cleanup_local_data_source.dart';
import 'package:expense_tracker/features/category_cleanup/data/repositories/category_cleanup_repository_impl.dart';
import 'package:expense_tracker/features/category_cleanup/domain/repositories/category_cleanup_repository.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/sheet_sync_coordinator.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_local_data_source.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';
import 'package:expense_tracker/features/interest/data/repositories/interest_repository_impl.dart';
import 'package:expense_tracker/features/interest/domain/repositories/interest_repository.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/exchange/data/datasources/exchange_rate_local_data_source.dart';
import 'package:expense_tracker/core/exchange/data/datasources/exchange_rate_remote_data_source.dart';
import 'package:expense_tracker/core/exchange/data/repositories/exchange_rate_repository_impl.dart';
import 'package:expense_tracker/core/exchange/domain/repositories/exchange_rate_repository.dart';
import 'package:expense_tracker/features/profile/domain/repositories/delete_account_repository.dart';

import '../../features/auth/domain/auth_repository.dart';

final GetIt getIt = GetIt.instance;

const _driveDioName = 'drive_dio';
const _exchangeDioName = 'exchange_dio';

Future<void> setupServiceLocator() async {
  // External — named Dio for Google Drive (auto-injects bearer token).
  getIt.registerLazySingleton<Dio>(
    () => DriveRemoteDataSource.createDio(
      () => getIt<AuthRepository>().getDriveAccessToken(),
    ),
    instanceName: _driveDioName,
  );

  // Plain Dio for the public rates API - deliberately without the Drive
  // auth interceptor, which would leak a Google token to a third party.
  getIt.registerLazySingleton<Dio>(
    () => Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
    )),
    instanceName: _exchangeDioName,
  );

  getIt.registerLazySingleton<AppDatabase>(() => AppDatabase());
  getIt.registerLazySingleton<FirebaseAuth>(() => FirebaseAuth.instance);
  getIt.registerLazySingleton<GoogleSignIn>(() => GoogleSignIn.instance);

  // Repositories
  getIt.registerLazySingleton<AuthRepository>(
    () => AuthRepositoryImpl(
      firebaseAuth: getIt(),
      googleSignIn: getIt(),
    ),
  );

  getIt.registerLazySingleton<DriveRemoteDataSource>(
    () => DriveRemoteDataSource(getIt(instanceName: _driveDioName)),
  );

  getIt.registerLazySingleton<BackupLocalDataSource>(
    () => BackupLocalDataSource(getIt<AppDatabase>()),
  );

  getIt.registerLazySingleton<BackupRemoteDataSource>(
    () => DriveBackupRemoteDataSource(getIt()),
  );

  getIt.registerLazySingleton<BackupScheduler>(
    () => WorkmanagerBackupScheduler(),
  );

  // Account manifest and single-device sign-in. Every Drive and sheet
  // writer asks the gate first.
  getIt.registerLazySingleton<AccountLocalDataSource>(() => AccountLocalDataSource(getIt()));
  getIt.registerLazySingleton<AccountRemoteDataSource>(() => DriveAccountRemoteDataSource(getIt()));
  getIt.registerLazySingleton<DeviceIdSource>(() => DeviceIdSource(getIt()));
  getIt.registerLazySingleton<AccountRepository>(
    () => AccountRepositoryImpl(local: getIt(), remote: getIt(), deviceId: getIt<DeviceIdSource>().id),
  );
  getIt.registerLazySingleton<DeviceGate>(() => DeviceGate(getIt()));

  getIt.registerLazySingleton<BackupRepository>(
    () => BackupRepositoryImpl(
      mayWrite: getIt<DeviceGate>().mayWrite,
      local: getIt(),
      remote: getIt(),
      scheduler: getIt(),
      schemaVersion: getIt<AppDatabase>().schemaVersion,
      tempDirectory: getTemporaryDirectory,
      restoreStagingFile: AppDatabase.getRestoreStagingFile,
      openDatabase: AppDatabase.fromFile,
    ),
  );

  getIt.registerLazySingleton<SheetSyncLocalDataSource>(
    () => SheetSyncLocalDataSource(getIt<AppDatabase>()),
  );

  getIt.registerLazySingleton<SheetsGateway>(
    () => GoogleSheetsGateway(
      GoogleSheetsGateway.createDio(() => getIt<AuthRepository>().getSheetsAccessToken()),
    ),
  );

  getIt.registerLazySingleton<SheetSyncRepository>(
    () => SheetSyncRepositoryImpl(local: getIt(), gateway: getIt(), mayWrite: getIt<DeviceGate>().mayWrite),
  );
  // The same instance: fixing a sheet row takes the sheet sync's lock.
  getIt.registerLazySingleton<UnreadableRowsRepository>(
    () => getIt<SheetSyncRepository>() as SheetSyncRepositoryImpl,
  );

  // On-device AI (optional; the model is downloaded only when asked).
  getIt.registerLazySingleton<LocalLlm>(GemmaLocalLlm.new, dispose: (llm) => llm.release());
  getIt.registerLazySingleton<OnDeviceAiCubit>(() => OnDeviceAiCubit(getIt()));
  getIt.registerLazySingleton<CategoryCleanupLocalDataSource>(() => CategoryCleanupLocalDataSource(getIt()));
  getIt.registerLazySingleton<CategoryCleanupRepository>(() => CategoryCleanupRepositoryImpl(getIt()));
  getIt.registerLazySingleton<CleanupAssistant>(() => CleanupAssistantImpl(getIt()));

  getIt.registerLazySingleton<SheetSyncCoordinator>(
    () => SheetSyncCoordinator(getIt()),
    dispose: (coordinator) => coordinator.stop(),
  );

  getIt.registerLazySingleton<FlutterLocalNotificationsPlugin>(() => FlutterLocalNotificationsPlugin());

  getIt.registerLazySingleton<InterestLocalDataSource>(
    () => InterestLocalDataSource(getIt<AppDatabase>()),
  );

  getIt.registerLazySingleton<InterestNotifier>(() => LocalInterestNotifier(getIt()));

  getIt.registerLazySingleton<InterestRepository>(
    () => InterestRepositoryImpl(
        local: getIt(), notifier: getIt(), sheetLocal: getIt(), gateway: getIt(), mayWrite: getIt<DeviceGate>().mayWrite),
  );

  getIt.registerLazySingleton<DeleteAccountLocalDataSource>(
    () => DeleteAccountLocalDataSource(),
  );

  getIt.registerLazySingleton<DeleteAccountRepository>(
    () => DeleteAccountRepositoryImpl(getIt(), getIt(), getIt(), getIt()),
  );

  getIt.registerLazySingleton<SettingsLocalDataSource>(
    () {
      final db = getIt<AppDatabase>();
      return SettingsLocalDataSource(
        db.expenseDao,
        db.keyValueStoreDao,
        db.customIconDao,
      );
    },
  );

  getIt.registerLazySingleton<SettingsRepository>(
    () => SettingsRepositoryImpl(getIt()),
  );

  getIt.registerLazySingleton<ExchangeRateRemoteDataSource>(
    () => ExchangeRateRemoteDataSource(getIt(instanceName: _exchangeDioName)),
  );

  getIt.registerLazySingleton<ExchangeRateLocalDataSource>(
    () => ExchangeRateLocalDataSource(getIt<AppDatabase>().keyValueStoreDao),
  );

  getIt.registerLazySingleton<ExchangeRateRepository>(
    () => ExchangeRateRepositoryImpl(
      remoteDataSource: getIt(),
      localDataSource: getIt(),
    ),
  );

  getIt.registerLazySingleton<AddExpenseLocalDataSource>(
    () => AddExpenseLocalDataSource(
      getIt<AppDatabase>().expenseDao,
      getIt<SettingsLocalDataSource>(),
      getIt<ExchangeRateRepository>(),
    ),
  );

  getIt.registerLazySingleton<AddExpenseRepository>(
    () => AddExpenseRepositoryImpl(getIt()),
  );

  getIt.registerLazySingleton<FinanceLocalDataSource>(
    () => FinanceLocalDataSource(
      getIt<AppDatabase>().expenseDao,
      getIt<SettingsLocalDataSource>(),
      getIt<ExchangeRateRepository>(),
    ),
  );

  getIt.registerLazySingleton<FinanceRepository>(
    () => FinanceRepositoryImpl(getIt()),
  );

  getIt.registerLazySingleton<TransactionLocalDataSource>(
    () => TransactionLocalDataSource(
      getIt<AppDatabase>().expenseDao,
      getIt<SettingsLocalDataSource>(),
      getIt<ExchangeRateRepository>(),
    ),
  );

  getIt.registerLazySingleton<TransactionRepository>(
    () => TransactionRepositoryImpl(getIt()),
  );

  // Cubits
  getIt.registerFactory<LoginCubit>(() => LoginCubit(getIt(), getIt()));
  getIt.registerLazySingleton<FinanceCubit>(() => FinanceCubit(getIt()));
  getIt.registerFactory<CategoryChartCubit>(() => CategoryChartCubit(getIt()));
  getIt.registerLazySingleton<ProfileCubit>(() => ProfileCubit(getIt(), getIt()));
  getIt.registerFactory<DeleteAccountCubit>(() => DeleteAccountCubit(getIt()));
  getIt.registerLazySingleton<SettingsCubit>(() => SettingsCubit(getIt()));
  getIt.registerLazySingleton<ExchangeRateCubit>(
    () => ExchangeRateCubit(getIt()),
  );
}

/// Close all DB-backed cubits/singletons and rebuild the service locator,
/// so stale DAO references don't linger (e.g. after account deletion).
Future<void> resetServiceLocator() async {
  await tearDownServiceLocator();
  await startServiceLocator();
}

/// Closes every DB-backed cubit and the database, then empties the locator.
/// Nothing holds the database file open afterwards.
Future<void> tearDownServiceLocator() async {
  // Close stream-holding cubits before wiping them.
  if (getIt.isRegistered<FinanceCubit>()) {
    await getIt<FinanceCubit>().close();
  }
  if (getIt.isRegistered<SettingsCubit>()) {
    await getIt<SettingsCubit>().close();
  }
  if (getIt.isRegistered<ProfileCubit>()) {
    await getIt<ProfileCubit>().close();
  }
  if (getIt.isRegistered<ExchangeRateCubit>()) {
    await getIt<ExchangeRateCubit>().close();
  }
  if (getIt.isRegistered<SheetSyncCoordinator>()) {
    await getIt<SheetSyncCoordinator>().stop();
  }
  if (getIt.isRegistered<AppDatabase>()) {
    await getIt<AppDatabase>().close();
  }

  await getIt.reset();
}

Future<void> startServiceLocator() async {
  await setupServiceLocator();
  // The rebuilt locator has a new device gate to watch.
  DeviceWatch.start();
  // Listens to the (new) database for changes to send to the sheet.
  getIt<SheetSyncCoordinator>().start();
}

/// Moves a restored database (see `RestoreNeedsReload`) over the live file
/// and remounts the app against it.
Future<void> swapInRestoredDatabase(String stagedFilePath) async {
  // Close every connection to the live file, replace it, and only then
  // rebuild: the rebuilt locator opens the database at once (the sheet
  // coordinator starts listening), and a connection opened before the
  // rename keeps pointing at the replaced file (SQLITE_READONLY_DBMOVED).
  await tearDownServiceLocator();
  await AppDatabase.replaceDatabaseFile(File(stagedFilePath));
  await startServiceLocator();
  // Force the widget tree to remount so all BlocBuilders re-resolve
  // getIt<...>() against the new singletons.
  Phoenix.rebirth();
}
