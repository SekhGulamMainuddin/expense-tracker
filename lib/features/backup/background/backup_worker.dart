import 'dart:ui';

import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../data/datasources/background_drive_token.dart';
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
      if (email == null) return true; // Signed out since scheduling.

      final token = BackgroundDriveToken(email);
      // No token means Drive access was revoked or needs a prompt: retrying
      // cannot fix that, so report success and wait for the next window.
      if (await token.get() == null) return true;

      final repository = BackupRepositoryImpl(
        local: local,
        remote: DriveBackupRemoteDataSource(
          DriveRemoteDataSource(DriveRemoteDataSource.createDio(token.get)),
        ),
        scheduler: WorkmanagerBackupScheduler(),
        schemaVersion: db.schemaVersion,
        tempDirectory: getTemporaryDirectory,
        restoreStagingFile: AppDatabase.getRestoreStagingFile,
        openDatabase: AppDatabase.fromFile,
      );

      final result = await repository.backUpIfDue();
      // `false` asks Android's WorkManager to retry with backoff, which
      // suits the failures left here: network drops and Drive hiccups.
      return result.fold((_) => true, (_) => false);
    } catch (_) {
      return false;
    } finally {
      await db.close();
    }
  });
}
