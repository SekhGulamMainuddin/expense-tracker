import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';

sealed class BackupState {}

final class BackupLoading extends BackupState {}

/// Every state after the first load carries the status to display.
sealed class BackupLoaded extends BackupState {
  BackupLoaded(this.status);

  final BackupStatus status;
}

final class BackupIdle extends BackupLoaded {
  BackupIdle(super.status);
}

final class BackupUploading extends BackupLoaded {
  BackupUploading(super.status);
}

final class BackupRestoring extends BackupLoaded {
  BackupRestoring(super.status);
}

/// A finished action with a message to show once (snackbar).
final class BackupNotice extends BackupLoaded {
  BackupNotice(super.status, this.message, {this.namedArgs});

  final String message;
  final Map<String, String>? namedArgs;
}

final class BackupFailed extends BackupLoaded {
  BackupFailed(super.status, this.message);

  final String message;
}

/// Status could not even be read; nothing else to show.
final class BackupUnavailable extends BackupState {
  BackupUnavailable(this.message);

  final String message;
}
