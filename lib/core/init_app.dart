import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/exchange/domain/repositories/exchange_rate_repository.dart';
import 'package:expense_tracker/firebase_options.dart';
import 'package:flutter/services.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/navigation/app_router.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:workmanager/workmanager.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/backup/background/backup_worker.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/sheet_sync_coordinator.dart';

Future<void> initApp() async {
  await EasyLocalization.ensureInitialized();

  await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform
  );
  await GoogleSignIn.instance.initialize();

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  await setupServiceLocator();
  AppRouter.instance;

  // Rates are only needed for display/normalization, so never block startup
  // on the network - the cached or fallback table is already usable.
  unawaited(getIt<ExchangeRateRepository>().refreshIfStale());

  await Workmanager().initialize(backupCallbackDispatcher);
  unawaited(_startAutoBackup());

  // Sends expense changes to the linked Google Sheet as they happen.
  getIt<SheetSyncCoordinator>()
    ..start()
    ..onAppResumed();
}

/// Schedules the background job for a signed-in user (also covers installs
/// that predate it), then backs up if one is overdue.
Future<void> _startAutoBackup() async {
  final email = getIt<AuthRepository>().currentUserEmail;
  if (email == null) return;
  final backup = getIt<BackupRepository>();
  await backup.enableAutoBackup(accountEmail: email);
  await backup.backUpIfDue();
}
