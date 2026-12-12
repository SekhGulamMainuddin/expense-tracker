import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../domain/entities/interest_quarter.dart';

/// Schedules the interest reminders on the device.
abstract interface class InterestNotifier {
  /// Makes the scheduled reminders exactly [reminders]: anything else
  /// scheduled before (settled or postponed quarters) is cancelled.
  Future<void> replaceAll(List<PlannedReminder> reminders);

  /// Asks for permission to post notifications (Android 13+, iOS).
  Future<void> requestPermission();
}

/// Action ids on the reminder.
abstract final class InterestActions {
  static const settled = 'interest_settled';
  static const delayed = 'interest_delayed';
}

class LocalInterestNotifier implements InterestNotifier {
  LocalInterestNotifier(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;

  static const _channelId = 'interest_reminders';
  static Future<void>? _timeZoneReady;

  /// Notification ids this feature owns; others are left alone.
  static bool ownsId(int id) => id >= 70000 && id < 80000;

  /// Loads time zone data and the device's zone, once per isolate, so
  /// "10:00" means 10:00 where the phone is.
  static Future<void> ensureTimeZone() => _timeZoneReady ??= () async {
        tzdata.initializeTimeZones();
        try {
          final zone = await FlutterTimezone.getLocalTimezone();
          tz.setLocalLocation(tz.getLocation(zone.identifier));
        } catch (_) {
          // Unknown zone: stay on UTC rather than fail to remind at all.
        }
      }();

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      'Interest reminders',
      channelDescription: 'Reminds you to remove quarterly bank interest from your account.',
      importance: Importance.high,
      priority: Priority.high,
      actions: [
        AndroidNotificationAction(InterestActions.settled, 'Settled', showsUserInterface: true),
        AndroidNotificationAction(InterestActions.delayed, 'Bank delayed'),
      ],
    ),
    iOS: DarwinNotificationDetails(categoryIdentifier: 'interest'),
  );

  /// iOS shows the buttons through a category registered at start-up.
  static final darwinCategories = [
    DarwinNotificationCategory('interest', actions: [
      DarwinNotificationAction.plain(InterestActions.settled, 'Settled',
          options: {DarwinNotificationActionOption.foreground}),
      DarwinNotificationAction.plain(InterestActions.delayed, 'Bank delayed'),
    ]),
  ];

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async {
    await ensureTimeZone();
    for (final pending in await _plugin.pendingNotificationRequests()) {
      if (ownsId(pending.id)) await _plugin.cancel(id: pending.id);
    }
    for (final r in reminders) {
      final q = r.quarter;
      await _plugin.zonedSchedule(
        id: q.notificationId,
        title: 'Remove interest for ${q.label}',
        body: 'Your bank credits interest on the last day of the quarter. Move it out of your account, '
            'then tap Settled to record the amount, or Bank delayed if it has not arrived.',
        scheduledDate: tz.TZDateTime.from(r.firstAt, tz.local),
        notificationDetails: _details,
        // Inexact: no exact-alarm permission needed; a few minutes late is fine.
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        // Repeats daily at this time until cancelled.
        matchDateTimeComponents: DateTimeComponents.time,
        payload: q.key,
      );
    }
  }

  @override
  Future<void> requestPermission() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      await _plugin
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, sound: true, badge: false);
    }
  }
}
