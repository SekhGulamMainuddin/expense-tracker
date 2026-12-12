import 'package:expense_tracker/core/error/result.dart';

import '../entities/backup_frequency.dart';
import '../entities/backup_status.dart';

/// Incremental Google Drive backup.
///
/// Drive holds one compressed snapshot of the database plus a chain of small
/// compressed deltas (rows changed since the previous backup), tied together
/// by a manifest. A routine backup uploads only a delta; once the deltas grow
/// large relative to the snapshot they are folded into a fresh snapshot.
abstract interface class BackupRepository {
  ResultFuture<BackupStatus> getStatus();

  ResultVoid setFrequency(BackupFrequency frequency);

  /// Backs up if the chosen frequency says one is due. Cheap when it is not:
  /// no network call is made.
  ResultFuture<BackupOutcome> backUpIfDue();

  /// Backs up now regardless of the schedule ("Back up now").
  ResultFuture<BackupOutcome> backUpNow();

  /// Brings this device up to date with the Drive backup, downloading only
  /// what it is missing. See [RestoreOutcome] for what the caller must do.
  ResultFuture<RestoreOutcome> restore();

  /// Turns on the background job for the signed-in Google account, whose
  /// email the job needs to get a Drive token without any UI.
  ResultVoid enableAutoBackup({required String accountEmail});

  /// Stops the background job and forgets the account (sign-out).
  ResultVoid disableAutoBackup();

  /// Deletes every backup file from Drive (account deletion).
  ResultVoid deleteRemoteBackup();
}
