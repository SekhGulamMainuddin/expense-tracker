import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheet_sync_local_data_source.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';

import '../../domain/entities/interest_quarter.dart';
import '../../domain/repositories/interest_repository.dart';
import '../datasources/interest_local_data_source.dart';
import '../datasources/interest_notifier.dart';
import '../sheet/interest_sheet.dart';

class InterestRepositoryImpl implements InterestRepository {
  InterestRepositoryImpl({
    required InterestLocalDataSource local,
    required InterestNotifier notifier,
    required SheetSyncLocalDataSource sheetLocal,
    required SheetsGateway gateway,
    Future<bool> Function()? mayWrite,
    DateTime Function()? clock,
  })  : _local = local,
        _mayWrite = mayWrite ?? _always,
        _notifier = notifier,
        _sheetLocal = sheetLocal,
        _gateway = gateway,
        _now = clock ?? DateTime.now;

  final InterestLocalDataSource _local;

  /// False once another phone has taken over the account.
  final Future<bool> Function() _mayWrite;

  static Future<bool> _always() async => true;
  final InterestNotifier _notifier;
  final SheetSyncLocalDataSource _sheetLocal;
  final SheetsGateway _gateway;
  final DateTime Function() _now;

  @override
  ResultFuture<List<InterestQuarter>> quarters() => _guard(_local.all);

  @override
  ResultVoid refresh() => _guard(() async {
        // The sheet first: on first use it brings in the settled history,
        // so tracking starts after the last quarter already settled there.
        String? sheetError;
        try {
          await _syncSheet();
        } catch (e) {
          sheetError = '$e'; // Offline: reminders must still be scheduled.
        }
        final known = await _local.all();
        for (final q in InterestSchedule.missing(known, _now())) {
          await _local.save(InterestQuarter.pending(q));
        }
        await _reschedule();
        if (sheetError != null) throw Exception('Could not update the sheet: $sheetError');
      });

  @override
  ResultVoid settle(Quarter quarter, double amount) => _guard(() async {
        final q = await _local.get(quarter) ?? InterestQuarter.pending(quarter);
        await _local.save(InterestQuarter(
          quarter: quarter,
          amount: amount,
          settledAt: _now(),
          remindFrom: q.remindFrom,
          delays: q.delays,
          inSheet: false,
        ));
        await _reschedule();
        // Written to the sheet now if possible, else on the next refresh.
        try {
          await _syncSheet();
        } catch (_) {}
      });

  @override
  ResultVoid delay(Quarter quarter) => _guard(() async {
        final q = await _local.get(quarter);
        if (q == null || q.isSettled) return;
        await _local.save(InterestSchedule.delay(q, _now()));
        await _reschedule();
      });

  @override
  ResultVoid requestPermissionOnce() => _guard(() async {
        if (await _local.permissionAsked()) return;
        await _local.markPermissionAsked();
        await _notifier.requestPermission();
      });

  Future<void> _reschedule() async => _notifier.replaceAll(InterestSchedule.plan(await _local.all(), _now()));

  /// Pulls settlements typed into the sheet, then pushes the app's.
  Future<void> _syncSheet() async {
    // Only the app's own sheet: the user's original is never written to,
    // and its interest history comes along in the copy.
    final spreadsheetId = (await _sheetLocal.getConnection())?.appSpreadsheetId;
    if (spreadsheetId == null || !await _mayWrite()) return;
    final info = await _gateway.getInfo(spreadsheetId);
    final tabInfo = info.tab(InterestSheet.title);
    if (tabInfo == null) return;
    final tab = await _gateway.readTab(spreadsheetId, tabInfo);

    final known = {for (final q in await _local.all()) q.quarter: q};
    for (final row in InterestSheet.parse(tab)) {
      final amount = row.amount;
      if (amount == null) continue;
      final app = known[row.quarter];
      if (app == null || !app.isSettled) {
        // Settled in the sheet (history on first use, or typed there).
        await _local.save(InterestQuarter(
          quarter: row.quarter,
          amount: amount,
          settledAt: app?.settledAt ?? _now(),
          remindFrom: app?.remindFrom ?? row.quarter.dueDate,
          delays: app?.delays ?? 0,
          inSheet: true,
        ));
      } else if (app.inSheet && app.amount != amount) {
        // Corrected in the sheet after it was written there.
        await _local.save(app.copyWith(amount: amount));
      }
    }

    for (final q in (await _local.all()).reversed) {
      if (!q.isSettled || q.inSheet) continue;
      final edits = InterestSheet.upsert(tab, q.quarter, q.amount!);
      await _gateway.apply(spreadsheetId, edits);
      tab.apply(edits); // Keep the local copy in step for the next row.
      await _local.save(q.copyWith(inSheet: true));
    }
  }

  ResultFuture<T> _guard<T>(Future<T> Function() body) async {
    try {
      return Success(await body());
    } on SheetAccessException catch (e) {
      return Error(AuthFailure(e.message));
    } catch (e) {
      return Error(ServerFailure('$e'));
    }
  }
}
