import 'dart:ui';

import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../data/datasources/interest_local_data_source.dart';
import '../data/datasources/interest_notifier.dart';
import '../data/repositories/interest_repository_impl.dart';
import '../domain/entities/interest_quarter.dart';

/// Sets up the notifications plugin and routes taps and buttons on the
/// interest reminder.
abstract final class InterestNotifications {
  static InitializationSettings get settings => InitializationSettings(
        android: const AndroidInitializationSettings('@mipmap/launcher_icon'),
        iOS: DarwinInitializationSettings(
          // Asked for explicitly (InterestNotifier.requestPermission), not
          // the moment the app starts.
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: LocalInterestNotifier.darwinCategories,
        ),
      );

  /// In the app. [onOpen] shows the interest screen for a quarter;
  /// [onDelayed] handles "Bank delayed" while the app is running.
  /// Returns the quarter if the app was launched from a reminder.
  static Future<Quarter?> initialize(
    FlutterLocalNotificationsPlugin plugin, {
    required void Function(Quarter quarter) onOpen,
    required Future<void> Function(Quarter quarter) onDelayed,
  }) async {
    await plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) async {
        final quarter = Quarter.parseKey(response.payload);
        if (quarter == null) return;
        if (response.actionId == InterestActions.delayed) {
          await onDelayed(quarter);
        } else {
          onOpen(quarter);
        }
      },
      onDidReceiveBackgroundNotificationResponse: interestNotificationBackgroundHandler,
    );
    final launch = await plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp != true) return null;
    final response = launch!.notificationResponse;
    if (response?.actionId == InterestActions.delayed) return null;
    return Quarter.parseKey(response?.payload);
  }
}

/// "Bank delayed" pressed while the app is not running: postpone in a
/// headless isolate, without opening the app.
@pragma('vm:entry-point')
Future<void> interestNotificationBackgroundHandler(NotificationResponse response) async {
  if (response.actionId != InterestActions.delayed) return;
  final quarter = Quarter.parseKey(response.payload);
  if (quarter == null) return;

  DartPluginRegistrant.ensureInitialized();
  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(settings: InterestNotifications.settings);
  final db = AppDatabase();
  try {
    await InterestRepositoryImpl(
      local: InterestLocalDataSource(db),
      notifier: LocalInterestNotifier(plugin),
      sheetLocal: SheetSyncLocalDataSource(db),
      // Postponing never touches the sheet.
      gateway: GoogleSheetsGateway(GoogleSheetsGateway.createDio(() async => null)),
    ).delay(quarter);
  } finally {
    await db.close();
  }
}
