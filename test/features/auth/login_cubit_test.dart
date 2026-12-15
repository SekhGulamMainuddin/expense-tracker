import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/account/data/device_gate.dart';
import 'package:expense_tracker/features/account/domain/entities/account_manifest.dart';
import 'package:expense_tracker/features/account/domain/repositories/account_repository.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/auth/presentation/cubit/login_cubit.dart';
import 'package:expense_tracker/features/auth/presentation/cubit/login_state.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';

/// What sign-in did, in order.
final steps = <String>[];

class _Credential implements UserCredential {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Auth implements AuthRepository {
  bool sheetsGranted = true;
  bool sheetsGrantedOnAsk = true;

  @override
  String? get currentUserEmail => 'me@example.com';

  @override
  ResultFuture<UserCredential> signInWithGoogle() async {
    steps.add('signIn');
    return Success(_Credential());
  }

  @override
  Future<bool> isDrivePermissionGranted() async => true;

  @override
  Future<String?> getSheetsAccessToken() async => sheetsGranted ? 'token' : null;

  @override
  ResultVoid requestSheetsPermission() async {
    steps.add('askSheets');
    return sheetsGrantedOnAsk ? const Success(null) : Error(const AuthFailure('declined'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Backup implements BackupRepository {
  ResultFuture<RestoreOutcome> Function() onRestore = () async => Success(RestoreNoBackup());

  @override
  ResultFuture<RestoreOutcome> restore() {
    steps.add('restore');
    return onRestore();
  }

  @override
  ResultVoid enableAutoBackup({required String accountEmail}) async {
    steps.add('autoBackup');
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Account implements AccountRepository {
  AccountManifest? manifest;

  @override
  ResultVoid claimThisDevice() async {
    steps.add('claim');
    return const Success(null);
  }

  @override
  ResultFuture<AccountManifest?> read() async => Success(manifest);

  @override
  ResultFuture<DeviceCheck> check() async => Success(DeviceActive());

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Sheets implements SheetSyncRepository {
  _Sheets(this.status);

  SheetSyncStatus status;
  final adopted = <String?>[];

  @override
  ResultFuture<SheetSyncStatus> getStatus() async => Success(status);

  @override
  ResultVoid adoptSheets({
    required String importSpreadsheetId,
    required String importTitle,
    String? appSpreadsheetId,
    String? appTitle,
  }) async {
    adopted
      ..add(importSpreadsheetId)
      ..add(appSpreadsheetId);
    status = _status(linked: true, imported: appSpreadsheetId != null, app: appTitle);
    return const Success(null);
  }

  @override
  ResultFuture<SyncReport> sync({bool fullScan = false}) async {
    steps.add('sheetSync${fullScan ? ':full' : ''}');
    return Success(SyncReport());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

SheetSyncStatus _status({bool linked = false, bool imported = false, String? app}) => SheetSyncStatus(
      spreadsheetTitle: linked ? 'Expenditure' : null,
      appSheetTitle: app,
      imported: imported,
      lastSyncAt: null,
      lastError: null,
      pendingChanges: 0,
      conflicts: 0,
      skippedRows: const [],
    );

void main() {
  late _Auth auth;
  late _Backup backup;
  late _Account account;
  late _Sheets sheets;
  late DeviceGate gate;

  Future<List<LoginState>> signIn() async {
    final cubit = LoginCubit(auth, backup);
    final states = <LoginState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.signInWithGoogle();
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    await cubit.close();
    return states;
  }

  setUp(() async {
    steps.clear();
    await getIt.reset();
    auth = _Auth();
    backup = _Backup();
    account = _Account();
    sheets = _Sheets(_status());
    gate = DeviceGate(account);
    getIt
      ..registerSingleton<AccountRepository>(account)
      ..registerSingleton<DeviceGate>(gate)
      ..registerSingleton<BackupRepository>(backup)
      ..registerSingleton<SheetSyncRepository>(sheets)
      ..registerSingleton<AuthRepository>(auth);
  });

  tearDown(() => getIt.reset());

  test('restore, then claim this phone, then auto-backup; no sheet means no sheet sync', () async {
    final states = await signIn();

    expect(steps, ['signIn', 'restore', 'claim', 'autoBackup']);
    expect(states.last, isA<LoginSuccess>());
    expect(states.whereType<LoginRestoring>(), hasLength(1));
    expect(await gate.mayWrite(), isTrue, reason: 'marked active without asking Drive');
  });

  test('a linked app sheet is synced right after, and the screen says so', () async {
    sheets.status = _status(linked: true, imported: true, app: 'Expenditure (Expense Tracker)');

    final states = await signIn();

    expect(steps, ['signIn', 'restore', 'claim', 'autoBackup', 'sheetSync:full']);
    final syncing = states.whereType<LoginSyncingSheet>().single;
    expect(syncing.sheetTitle, 'Expenditure (Expense Tracker)');
    expect(states.last, isA<LoginSuccess>());
  });

  test('sheets the account file knows but this phone does not are linked again, then synced', () async {
    account.manifest = AccountManifest(
      activeDeviceId: 'old',
      activeSince: DateTime(2026),
      importSheet: const SheetRef(id: 'orig', title: 'Expenditure'),
      appSheet: const SheetRef(id: 'app', title: 'Expenditure (Expense Tracker)'),
      categories: const [],
      updatedAt: DateTime(2026),
    );

    await signIn();

    expect(sheets.adopted, ['orig', 'app']);
    expect(steps.last, 'sheetSync:full');
  });

  test('no sync before the app sheet exists: the user\'s own sheet is never written to', () async {
    sheets.status = _status(linked: true, imported: true);

    final states = await signIn();

    expect(steps.where((s) => s.startsWith('sheetSync')), isEmpty);
    expect(states.last, isA<LoginSuccess>());
  });

  test('declining Sheets access still signs in, without a sheet sync', () async {
    sheets.status = _status(linked: true, imported: true, app: 'Copy');
    auth
      ..sheetsGranted = false
      ..sheetsGrantedOnAsk = false;

    final states = await signIn();

    expect(steps, contains('askSheets'));
    expect(steps.where((s) => s.startsWith('sheetSync')), isEmpty);
    expect(states.last, isA<LoginSuccess>());
  });

  test('a failed restore (offline) still claims the phone and signs in', () async {
    backup.onRestore = () async => Error(const DriveFailure('offline'));

    final states = await signIn();

    expect(steps, ['signIn', 'restore', 'claim', 'autoBackup']);
    expect(states.last, isA<LoginSuccess>());
  });
}
