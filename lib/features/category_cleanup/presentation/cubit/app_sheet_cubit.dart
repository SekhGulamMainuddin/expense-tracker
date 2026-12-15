import 'package:expense_tracker/features/account/domain/repositories/account_repository.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

sealed class AppSheetState {}

/// Nothing to offer: no sheet imported, or the app sheet already exists.
final class AppSheetNotOffered extends AppSheetState {}

final class AppSheetCanCreate extends AppSheetState {}

final class AppSheetCreating extends AppSheetState {}

final class AppSheetCreated extends AppSheetState {
  AppSheetCreated(this.title);

  final String title;
}

final class AppSheetFailed extends AppSheetState {
  AppSheetFailed(this.message);

  final String message;
}

/// "Create my app sheet" at the end of the clean-up.
class AppSheetCubit extends Cubit<AppSheetState> {
  AppSheetCubit(this._sheets, this._account) : super(AppSheetNotOffered());

  final SheetSyncRepository _sheets;
  final AccountRepository _account;

  Future<void> load() async {
    final status = (await _sheets.getStatus()).dataOrNull;
    if (isClosed) return;
    final offer = status != null && status.isLinked && status.imported && !status.hasAppSheet;
    emit(offer ? AppSheetCanCreate() : AppSheetNotOffered());
  }

  Future<void> create() async {
    if (state is! AppSheetCanCreate && state is! AppSheetFailed) return;
    emit(AppSheetCreating());
    final result = await _sheets.createAppSheet();
    if (isClosed) return;
    await result.fold(
      (title) async {
        // The account manifest keeps both sheets.
        await _account.publishIfChanged();
        if (!isClosed) emit(AppSheetCreated(title));
      },
      (failure) async => emit(AppSheetFailed(failure.message)),
    );
  }
}
