import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/account/data/datasources/account_local_data_source.dart';
import 'package:expense_tracker/features/account/data/datasources/account_remote_data_source.dart';
import 'package:expense_tracker/features/account/data/repositories/account_repository_impl.dart';
import 'package:expense_tracker/features/account/domain/entities/account_manifest.dart';
import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:expense_tracker/features/sheet_sync/data/repositories/sheet_sync_repository_impl.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_local_data_source.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';
import 'package:expense_tracker/features/interest/data/repositories/interest_repository_impl.dart';
import 'package:expense_tracker/features/interest/presentation/interest_notifications.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import 'package:expense_tracker/core/auth_background_token.dart';
import 'package:expense_tracker/features/auth/data/repositories/auth_repository_impl.dart';
import '../data/datasources/backup_local_data_source.dart';
import '../data/datasources/backup_remote_data_source.dart';
import '../data/datasources/backup_scheduler.dart';
import '../data/repositories/backup_repository_impl.dart';

/// Entry point the OS calls in a fresh background isolate, even when the
/// app is closed. It builds only what the backup needs (no GetIt, no
/// Firebase, no UI) and closes the database before returning.
@pragma('vm:entry-point')
void backupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    DartPluginRegistrant.ensureInitialized();
    final db = AppDatabase();
    try {
      final local = BackupLocalDataSource(db);
      final email = await local.getAccountEmail();
      // A phone another phone has replaced does nothing at all here; the app
      // clears it on its next start.
      if (await AccountLocalDataSource(db).replaced()) return true;
      final token = email == null ? null : BackgroundGoogleToken(email, AuthRepositoryImpl.driveScope);
      final drive = token == null ? null : DriveRemoteDataSource(DriveRemoteDataSource.createDio(token.get));
      final account = AccountLocalDataSource(db);

      // Another phone may have taken over the account: then this one writes
      // nothing (not to Drive, not to the sheet), and the app signs out on
      // its next start, offline or not.
      if (token != null && drive != null && await token.get() != null) {
        final check = await AccountRepositoryImpl(
          local: account,
          remote: DriveAccountRemoteDataSource(drive),
          deviceId: account.deviceId,
        ).check();
        if (check.dataOrNull is DeviceReplaced) {
          debugPrint('[backup-worker] another phone took over: nothing written');
          return true;
        }
      }

      // Interest reminders need no account: track a new quarter and keep
      // the daily reminders scheduled even if the app is never opened.
      await _refreshInterest(db, email);
      if (email == null || token == null || drive == null) return true; // Signed out since scheduling.

      // Changes the app could not send to the linked sheet (offline, app
      // closed right after an edit) and edits made in the sheet meanwhile.
      final sheetOk = await _syncSheet(db, email);
      if (!sheetOk) debugPrint('[backup-worker] sheet sync failed');

      // No token means Drive access was revoked or needs a prompt: retrying
      // cannot fix that, so report success and wait for the next window.
      if (await token.get() == null) return sheetOk;

      final repository = BackupRepositoryImpl(
        local: local,
        remote: DriveBackupRemoteDataSource(drive),
        scheduler: WorkmanagerBackupScheduler(),
        schemaVersion: db.schemaVersion,
        tempDirectory: getTemporaryDirectory,
        restoreStagingFile: AppDatabase.getRestoreStagingFile,
        openDatabase: AppDatabase.fromFile,
      );

      final result = await repository.backUpIfDue();
      // `false` asks Android's WorkManager to retry with backoff, which
      // suits the failures left here: network drops and Drive hiccups.
      return result.fold((_) => sheetOk, (failure) {
        debugPrint('[backup-worker] backup failed: ${failure.message}');
        return false;
      });
    } catch (e, stack) {
      debugPrint('[backup-worker] crashed: $e\n$stack');
      return false;
    } finally {
      await db.close();
    }
  });
}

/// `false` asks for a retry; a sheet that is not linked, or whose access was
/// revoked, is not something a retry can fix.
Future<bool> _syncSheet(AppDatabase db, String email) async {
  final local = SheetSyncLocalDataSource(db);
  if ((await local.getConnection())?.imported != true) return true;
  final token = BackgroundGoogleToken(email, AuthRepositoryImpl.sheetsScope);
  if (await token.get() == null) return true;
  final repository = SheetSyncRepositoryImpl(
    local: local,
    gateway: GoogleSheetsGateway(GoogleSheetsGateway.createDio(token.get)),
  );
  return (await repository.sync()).isSuccess;
}

Future<void> _refreshInterest(AppDatabase db, String? email) async {
  try {
    await LocalInterestNotifier.ensureTimeZone();
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(settings: InterestNotifications.settings);
    final sheetsToken = email == null ? null : BackgroundGoogleToken(email, AuthRepositoryImpl.sheetsScope);
    await InterestRepositoryImpl(
      local: InterestLocalDataSource(db),
      notifier: LocalInterestNotifier(plugin),
      sheetLocal: SheetSyncLocalDataSource(db),
      gateway: GoogleSheetsGateway(GoogleSheetsGateway.createDio(() async => sheetsToken?.get())),
    ).refresh();
  } catch (_) {
    // Reminders are retried on the next run or app open.
  }
}
