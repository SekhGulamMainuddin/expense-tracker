import 'dart:io';

import 'package:workmanager/workmanager.dart';

/// Registers the OS-level job that runs the backup while the app is closed.
abstract interface class BackupScheduler {
  Future<void> schedule();

  Future<void> cancel();
}

class WorkmanagerBackupScheduler implements BackupScheduler {
  /// Also the iOS BGTaskScheduler identifier, so it must match
  /// `BGTaskSchedulerPermittedIdentifiers` in `ios/Runner/Info.plist`.
  static const String taskId = 'com.expense.tracker.backup';

  /// How often the OS wakes the job to check whether a backup is due. Shorter
  /// than a day so a "daily" backup does not slip by a day when the OS runs
  /// the job late; a wake-up with nothing due makes no network call.
  static const Duration checkInterval = Duration(hours: 6);

  @override
  Future<void> schedule() => Workmanager().registerPeriodicTask(
        taskId,
        taskId,
        frequency: checkInterval,
        // iOS ignores frequency and uses this as the earliest next run.
        initialDelay: Platform.isIOS ? checkInterval : null,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );

  @override
  Future<void> cancel() => Workmanager().cancelByUniqueName(taskId);
}
