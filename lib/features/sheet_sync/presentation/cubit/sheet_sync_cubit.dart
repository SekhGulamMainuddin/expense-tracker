import 'dart:async';

import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'sheet_sync_state.dart';

class SheetSyncCubit extends Cubit<SheetSyncState> {
  SheetSyncCubit(this._repository, this._auth) : super(SheetSyncLoading()) {
    // The card's "waiting to sync" count follows changes as they happen.
    _pending = _repository.watchPendingChanges().listen((_) => _refresh(), onError: (_) {});
  }

  final SheetSyncRepository _repository;
  final AuthRepository _auth;
  StreamSubscription<int>? _pending;

  bool get _busy => state is SheetSyncWorking;

  Future<({SheetSyncStatus status, List<SheetConflictEntry> conflicts})?> _read() async {
    final status = (await _repository.getStatus()).dataOrNull;
    if (status == null) return null;
    return (status: status, conflicts: (await _repository.conflicts()).dataOrNull ?? const []);
  }

  Future<void> load() => _refresh(force: true);

  Future<void> _refresh({bool force = false}) async {
    if (_busy && !force) return;
    final data = await _read();
    if (isClosed || data == null) return;
    emit(SheetSyncIdle(data.status, data.conflicts));
  }

  Future<void> connect(String link) async {
    final current = state;
    if (current is! SheetSyncLoaded || _busy) return;
    emit(SheetSyncWorking(current.status, current.conflicts, 'sheet.checking'));

    // The Sheets permission is asked for here, not at sign-in.
    final permission = await _auth.requestSheetsPermission();
    if (permission.isFailure) {
      if (!isClosed) emit(SheetSyncFailed(current.status, current.conflicts, 'sheet.permission_needed'));
      return;
    }
    final result = await _repository.connect(link);
    final data = await _read();
    if (isClosed || data == null) return;
    result.fold(
      (_) => emit(SheetSyncLinked(data.status, data.conflicts)),
      (failure) => emit(SheetSyncFailed(data.status, data.conflicts, failure.message)),
    );
  }

  /// Copies the imported sheet into the app's own, synced sheet.
  Future<void> createAppSheet() async {
    final current = state;
    if (current is! SheetSyncLoaded || _busy) return;
    emit(SheetSyncWorking(current.status, current.conflicts, 'sheet.creating_app_sheet'));
    final result = await _repository.createAppSheet();
    final data = await _read();
    if (isClosed || data == null) return;
    result.fold(
      (title) => emit(SheetSyncNotice(data.status, data.conflicts, 'sheet.app_sheet_created', namedArgs: {'title': title})),
      (failure) => emit(SheetSyncFailed(data.status, data.conflicts, failure.message)),
    );
  }

  Future<void> syncNow() async {
    final current = state;
    if (current is! SheetSyncLoaded || _busy) return;
    emit(SheetSyncWorking(current.status, current.conflicts, 'sheet.syncing'));
    final result = await _repository.sync(fullScan: true);
    final data = await _read();
    if (isClosed || data == null) return;
    result.fold(
      (report) => emit(SheetSyncNotice(data.status, data.conflicts, 'sheet.synced',
          namedArgs: {'count': '${report.changes}'})),
      (failure) => emit(SheetSyncFailed(data.status, data.conflicts, failure.message)),
    );
  }

  Future<void> disconnect() async {
    if (_busy) return;
    await _repository.disconnect();
    await _refresh(force: true);
  }

  Future<void> useSheetVersion(int conflictId) async {
    await _repository.useSheetVersion(conflictId);
    await _refresh(force: true);
  }

  Future<void> dismissConflict(int conflictId) async {
    await _repository.dismissConflict(conflictId);
    await _refresh(force: true);
  }

  @override
  Future<void> close() async {
    await _pending?.cancel();
    return super.close();
  }
}
