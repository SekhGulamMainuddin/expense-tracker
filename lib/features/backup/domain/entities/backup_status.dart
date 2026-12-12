import 'backup_frequency.dart';

/// What the Profile screen shows about the Drive backup.
class BackupStatus {
  const BackupStatus({
    required this.frequency,
    required this.lastSuccessAt,
    required this.lastUploadBytes,
    required this.totalBackupBytes,
    required this.pendingChanges,
  });

  final BackupFrequency frequency;

  /// When the last backup finished, including runs that had nothing new to
  /// upload. `null` if this device has never backed up.
  final DateTime? lastSuccessAt;

  /// Bytes sent by the last backup: a small delta on most days, the full
  /// compressed snapshot when one was taken, zero when nothing had changed.
  final int lastUploadBytes;

  /// Everything currently stored on Drive: snapshot plus deltas.
  final int totalBackupBytes;

  /// Rows changed since the last backup, waiting to be uploaded.
  final int pendingChanges;
}

/// Result of a backup attempt.
sealed class BackupOutcome {}

/// Not due yet, backups are manual-only, or another run holds the lock.
final class BackupSkipped extends BackupOutcome {}

/// Ran and finished; [uploadedBytes] is zero when nothing had changed.
final class BackupUploaded extends BackupOutcome {
  BackupUploaded({required this.uploadedBytes, required this.wasFullSnapshot});

  final int uploadedBytes;
  final bool wasFullSnapshot;
}

/// Result of pulling the Drive backup onto this device.
sealed class RestoreOutcome {}

/// Drive holds no backup for this account.
final class RestoreNoBackup extends RestoreOutcome {}

/// This device already had the backup's base snapshot, so only the missing
/// deltas were downloaded and applied to the live database ([appliedDeltas]
/// may be zero). Nothing needs reloading.
final class RestoreAppliedInPlace extends RestoreOutcome {
  RestoreAppliedInPlace({required this.appliedDeltas, required this.downloadedBytes});

  final int appliedDeltas;
  final int downloadedBytes;
}

/// A full replacement database was assembled at [stagedFilePath]. The caller
/// must close every connection, move it over the live file
/// (`AppDatabase.replaceDatabaseFile`) and reload the app.
final class RestoreNeedsReload extends RestoreOutcome {
  RestoreNeedsReload({required this.stagedFilePath, required this.downloadedBytes});

  final String stagedFilePath;
  final int downloadedBytes;
}
