import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';

sealed class SheetSyncState {}

final class SheetSyncLoading extends SheetSyncState {}

sealed class SheetSyncLoaded extends SheetSyncState {
  SheetSyncLoaded(this.status, this.conflicts);

  final SheetSyncStatus status;
  final List<SheetConflictEntry> conflicts;
}

final class SheetSyncIdle extends SheetSyncLoaded {
  SheetSyncIdle(super.status, super.conflicts);
}

final class SheetSyncWorking extends SheetSyncLoaded {
  SheetSyncWorking(super.status, super.conflicts, this.label);

  final String label;
}

/// The sheet was just linked: open the import screen.
final class SheetSyncLinked extends SheetSyncLoaded {
  SheetSyncLinked(super.status, super.conflicts);
}

final class SheetSyncNotice extends SheetSyncLoaded {
  SheetSyncNotice(super.status, super.conflicts, this.message, {this.namedArgs});

  final String message;
  final Map<String, String>? namedArgs;
}

final class SheetSyncFailed extends SheetSyncLoaded {
  SheetSyncFailed(super.status, super.conflicts, this.message);

  final String message;
}
