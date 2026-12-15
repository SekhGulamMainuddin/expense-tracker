import 'package:drift/native.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/features/account/data/datasources/account_local_data_source.dart';
import 'package:expense_tracker/features/account/data/datasources/account_remote_data_source.dart';
import 'package:expense_tracker/features/account/data/device_gate.dart';
import 'package:expense_tracker/features/account/data/models/account_manifest_model.dart';
import 'package:expense_tracker/features/account/data/repositories/account_repository_impl.dart';
import 'package:expense_tracker/features/account/domain/entities/account_manifest.dart';
import 'package:expense_tracker/features/backup/data/datasources/backup_local_data_source.dart';
import 'package:flutter_test/flutter_test.dart';

/// Drive's account.json, in memory; counts round trips and can go offline.
class _FakeDrive implements AccountRemoteDataSource {
  Map<String, dynamic>? json;
  int reads = 0;
  int writes = 0;
  bool offline = false;

  @override
  Future<({AccountManifestModel manifest, String fileId})?> read() async {
    if (offline) throw Exception('offline');
    reads++;
    final j = json;
    return j == null ? null : (manifest: AccountManifestModel.fromJson(j), fileId: 'f1');
  }

  @override
  Future<void> write(AccountManifestModel manifest, {String? existingFileId}) async {
    if (offline) throw Exception('offline');
    writes++;
    json = manifest.toJson();
  }

  String? get activeDevice => json?['activeDeviceId'] as String?;
}

void main() {
  late AppDatabase db;
  late AccountLocalDataSource local;
  late _FakeDrive drive;
  late DateTime now;

  AccountRepositoryImpl repoFor(String deviceId) =>
      AccountRepositoryImpl(local: local, remote: drive, deviceId: () async => deviceId, clock: () => now);

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    local = AccountLocalDataSource(db);
    drive = _FakeDrive();
    now = DateTime(2026, 12, 15, 10);
    await db.expenseDao.createCategory(title: 'Food', icon: 'r', color: 1);
  });

  tearDown(() => db.close());

  test('claiming publishes this phone, both sheets and the categories', () async {
    await db.keyValueStoreDao.setValue('sheet.importSpreadsheetId', 'original-123');
    await db.keyValueStoreDao.setValue(AppDatabase.sheetIdKey, 'app-456');
    await db.keyValueStoreDao.setValue('sheet.appReady', true);

    expect((await repoFor('phone-A').claimThisDevice()).isSuccess, isTrue);

    expect(drive.activeDevice, 'phone-A');
    final manifest = AccountManifestModel.fromJson(drive.json!).entity;
    expect(manifest.importSheet?.id, 'original-123');
    expect(manifest.appSheet?.id, 'app-456');
    expect(manifest.categories.single.title, 'Food');
  });

  test('an app sheet still being set up is not published', () async {
    await db.keyValueStoreDao.setValue(AppDatabase.sheetIdKey, 'half-made');

    await repoFor('phone-A').claimThisDevice();

    expect(AccountManifestModel.fromJson(drive.json!).entity.appSheet, isNull);
  });

  test('a phone with no manifest yet (older install) claims it on its first check', () async {
    final check = (await repoFor('phone-A').check()).dataOrNull;

    expect(check, isA<DeviceActive>());
    expect(drive.activeDevice, 'phone-A');
  });

  test('another phone signing in replaces this one, and it stays replaced offline', () async {
    await repoFor('phone-A').claimThisDevice();
    await repoFor('phone-B').claimThisDevice(); // shares the fake Drive, not the DB flag

    // phone-A's own database: no pending claim, just its id.
    await local.setClaimPending(false);
    final first = (await repoFor('phone-A').check()).dataOrNull;
    expect(first, isA<DeviceReplaced>());

    drive.offline = true;
    expect((await repoFor('phone-A').check()).dataOrNull, isA<DeviceReplaced>(), reason: 'remembered without network');
    expect(await repoFor('phone-A').wasReplacedInBackground(), isTrue);
  });

  test('a claim that had no network is retried before comparing, so the new phone is never signed out', () async {
    await repoFor('old-phone').claimThisDevice();
    await local.setClaimPending(false);

    drive.offline = true;
    expect((await repoFor('new-phone').claimThisDevice()).isFailure, isTrue);
    expect(drive.activeDevice, 'old-phone');

    drive.offline = false;
    final check = (await repoFor('new-phone').check()).dataOrNull;

    expect(check, isA<DeviceActive>(), reason: 'the manifest still named the old phone');
    expect(drive.activeDevice, 'new-phone');
  });

  test('offline checks are unknown, not a reason to sign out', () async {
    drive.offline = true;
    expect((await repoFor('phone-A').check()).dataOrNull, isA<DeviceUnknown>());
  });

  test('publishing makes no network call until something changed', () async {
    final repo = repoFor('phone-A');
    await repo.claimThisDevice();
    final reads = drive.reads;

    await repo.publishIfChanged();
    expect(drive.reads, reads, reason: 'unchanged: nothing sent, nothing read');

    await db.expenseDao.createCategory(title: 'Travel', icon: 't', color: 2);
    await repo.publishIfChanged();
    expect(AccountManifestModel.fromJson(drive.json!).entity.categories.map((c) => c.title), ['Food', 'Travel']);
  });

  test('a replaced phone never publishes over the new one', () async {
    await repoFor('phone-A').claimThisDevice();
    await repoFor('phone-B').claimThisDevice();
    await local.setClaimPending(false);
    await db.expenseDao.createCategory(title: 'From the old phone', icon: 'x', color: 3);
    final writes = drive.writes;

    await repoFor('phone-A').publishIfChanged();

    expect(drive.writes, writes);
    expect(drive.activeDevice, 'phone-B');
    expect(await local.replaced(), isTrue);
  });

  group('gate', () {
    test('refuses writes once replaced, and says so once', () async {
      await repoFor('phone-B').claimThisDevice();
      await local.setClaimPending(false);
      final gate = DeviceGate(repoFor('phone-A'), clock: () => now);
      var signals = 0;
      gate.replaced.listen((_) => signals++);

      expect(await gate.mayWrite(), isFalse);
      expect(await gate.mayWrite(), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(signals, 1);
    });

    test('checks once, then again on demand only after a while', () async {
      final gate = DeviceGate(repoFor('phone-A'), clock: () => now);
      expect(await gate.mayWrite(), isTrue);
      final reads = drive.reads;

      await gate.check(force: true);
      expect(drive.reads, reads, reason: 'checked moments ago');

      now = now.add(DeviceGate.recheckAfter);
      await gate.check(force: true);
      expect(drive.reads, reads + 1);
    });

    test('offline still allows writes (they need the network too) and stays unsettled', () async {
      drive.offline = true;
      final gate = DeviceGate(repoFor('phone-A'), clock: () => now);

      expect(await gate.mayWrite(), isTrue);
      expect(gate.unsettled, isTrue);
    });
  });

  test("a restore does not bring the other phone's per-device state along", () async {
    await local.saveDeviceId('other-phone');
    await local.markReplaced();
    await db.keyValueStoreDao.setValue('device.sheet.lastSyncAt', 'x');
    await db.keyValueStoreDao.setValue(AppDatabase.sheetIdKey, 'kept');

    await BackupLocalDataSource(db).resetTrackingAfterRestore();

    expect(await local.deviceId(), isNull);
    expect(await local.replaced(), isFalse);
    expect(await db.keyValueStoreDao.getValue<String>('device.sheet.lastSyncAt'), isNull);
    expect(await db.keyValueStoreDao.getValue<String>(AppDatabase.sheetIdKey), 'kept');
  });
}
