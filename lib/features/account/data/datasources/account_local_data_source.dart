import 'dart:convert';

import 'package:expense_tracker/core/database/app_database.dart';

import '../../domain/entities/account_manifest.dart';

/// What this phone knows about the account. Everything here is per-device
/// (`device.` keys), so it is never part of a backup.
class AccountLocalDataSource {
  AccountLocalDataSource(this._db);

  final AppDatabase _db;

  static const _prefix = '${AppDatabase.deviceStateKeyPrefix}account.';

  /// This install's Firebase Installation ID, saved by the app so the
  /// background job (which has no Firebase) can compare it.
  static const _deviceIdKey = '${_prefix}deviceId';
  static const _replacedKey = '${_prefix}replaced';
  static const _publishedKey = '${_prefix}published';

  /// Signed in, but the manifest does not name this phone yet (the claim
  /// had no network). Until it does, this phone must not compare itself
  /// with the manifest: it would find the old phone there.
  static const _claimPendingKey = '${_prefix}claimPending';

  // Linked-sheet keys, as the sheet sync stores them (backed up).
  static const _importSheetIdKey = 'sheet.importSpreadsheetId';
  static const _importSheetTitleKey = 'sheet.importTitle';
  static const _appSheetIdKey = AppDatabase.sheetIdKey;
  static const _appSheetTitleKey = 'sheet.title';
  static const _appSheetReadyKey = 'sheet.appReady';

  Future<String?> deviceId() => _db.keyValueStoreDao.getValue<String>(_deviceIdKey);

  Future<void> saveDeviceId(String id) => _db.keyValueStoreDao.setValue(_deviceIdKey, id);

  Future<bool> replaced() async => (await _db.keyValueStoreDao.getValue<bool>(_replacedKey)) ?? false;

  Future<void> markReplaced() => _db.keyValueStoreDao.setValue(_replacedKey, true);

  Future<bool> claimPending() async => (await _db.keyValueStoreDao.getValue<bool>(_claimPendingKey)) ?? false;

  Future<void> setClaimPending(bool pending) => pending
      ? _db.keyValueStoreDao.setValue(_claimPendingKey, true)
      : _db.keyValueStoreDao.deleteKey(_claimPendingKey);

  Future<String?> publishedFingerprint() => _db.keyValueStoreDao.getValue<String>(_publishedKey);

  Future<void> savePublishedFingerprint(String value) => _db.keyValueStoreDao.setValue(_publishedKey, value);

  Future<List<ManifestCategory>> categories() async => [
        for (final c in await _db.expenseDao.getAllCategories())
          ManifestCategory(id: c.id, title: c.title, parentId: c.parentId),
      ]..sort((a, b) => a.id.compareTo(b.id));

  Future<SheetRef?> importSheet() async {
    final id = await _db.keyValueStoreDao.getValue<String>(_importSheetIdKey);
    if (id == null) return null;
    return SheetRef(id: id, title: await _db.keyValueStoreDao.getValue<String>(_importSheetTitleKey) ?? '');
  }

  /// The sheet the app made, once set up.
  Future<SheetRef?> appSheet() async {
    final id = await _db.keyValueStoreDao.getValue<String>(_appSheetIdKey);
    final ready = await _db.keyValueStoreDao.getValue<bool>(_appSheetReadyKey) ?? false;
    if (id == null || !ready) return null;
    return SheetRef(id: id, title: await _db.keyValueStoreDao.getValue<String>(_appSheetTitleKey) ?? '');
  }

  /// What would be published: compared with the last publish to skip
  /// unchanged ones without touching the network.
  static String fingerprint(SheetRef? importSheet, SheetRef? appSheet, List<ManifestCategory> categories) =>
      jsonEncode([
        importSheet?.id,
        appSheet?.id,
        for (final c in categories) [c.id, c.title, c.parentId],
      ]);
}
