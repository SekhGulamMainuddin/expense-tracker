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
import 'package:expense_tracker/features/account/presentation/device_watch.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/backup/background/backup_worker.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/sheet_sync_coordinator.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';
import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/interest/domain/repositories/interest_repository.dart';
import 'package:expense_tracker/features/interest/presentation/interest_notifications.dart';
import 'package:expense_tracker/features/interest/presentation/screens/interest_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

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

  // One active phone per account: checked now, on resume, and when the
  // internet comes back. Before any backup or sheet write below.
  DeviceWatch.start();

  // Rates are only needed for display/normalization, so never block startup
  // on the network - the cached or fallback table is already usable.
  unawaited(getIt<ExchangeRateRepository>().refreshIfStale());

  await Workmanager().initialize(backupCallbackDispatcher);
  unawaited(_startAutoBackup());

  // Sends expense changes to the linked Google Sheet as they happen.
  getIt<SheetSyncCoordinator>()
    ..start()
    ..onAppResumed();

  await _startInterestReminders();
}

/// Interest reminders: route taps on them, then track quarters and
/// (re)schedule. Opening the app is one of the two times this runs; the
/// background job is the other.
Future<void> _startInterestReminders() async {
  await LocalInterestNotifier.ensureTimeZone();
  void open(Quarter quarter) => AppRouter.router.push(
        Uri(path: InterestScreen.routeName, queryParameters: {'quarter': quarter.key}).toString(),
      );
  final launchedFor = await InterestNotifications.initialize(
    getIt<FlutterLocalNotificationsPlugin>(),
    onOpen: open,
    onDelayed: (quarter) async {
      await getIt<InterestRepository>().delay(quarter);
    },
  );
  if (launchedFor != null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => open(launchedFor));
  }
  final interest = getIt<InterestRepository>();
  unawaited(() async {
    await interest.refresh();
    await interest.requestPermissionOnce();
  }());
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
