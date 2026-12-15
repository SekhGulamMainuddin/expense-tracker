import 'package:expense_tracker/core/error/result.dart';

import '../../domain/entities/account_manifest.dart';
import '../../domain/repositories/account_repository.dart';
import '../datasources/account_local_data_source.dart';
import '../datasources/account_remote_data_source.dart';
import '../models/account_manifest_model.dart';

class AccountRepositoryImpl implements AccountRepository {
  AccountRepositoryImpl({
    required AccountLocalDataSource local,
    required AccountRemoteDataSource remote,
    required Future<String?> Function() deviceId,
    DateTime Function()? clock,
  })  : _local = local,
        _remote = remote,
        _deviceId = deviceId,
        _now = clock ?? DateTime.now;

  final AccountLocalDataSource _local;
  final AccountRemoteDataSource _remote;

  /// This install's id: from Firebase in the app (and saved locally), from
  /// the saved copy in the background job.
  final Future<String?> Function() _deviceId;
  final DateTime Function() _now;

  Future<String> _requireDeviceId() async {
    final id = await _deviceId();
    if (id == null || id.isEmpty) throw StateError('This phone has no installation id yet.');
    return id;
  }

  @override
  ResultFuture<AccountManifest?> read() => _guard(() async => (await _remote.read())?.manifest.entity);

  @override
  ResultVoid claimThisDevice() async {
    await _local.setClaimPending(true);
    return _guard(_claim);
  }

  Future<void> _claim() async {
    final id = await _requireDeviceId();
    final existing = await _remote.read();
    await _write(existing, activeDeviceId: id, activeSince: _now());
    await _local.setClaimPending(false);
  }

  @override
  ResultFuture<DeviceCheck> check() async {
    if (await _local.replaced()) return Success(DeviceReplaced(_now()));
    try {
      if (await _local.claimPending()) {
        await _claim();
        return Success(DeviceActive());
      }
      final id = await _requireDeviceId();
      final existing = await _remote.read();
      if (existing == null) {
        // Signed in before the manifest existed: this phone is the one.
        await _write(null, activeDeviceId: id, activeSince: _now());
        return Success(DeviceActive());
      }
      final manifest = existing.manifest.entity;
      if (manifest.activeDeviceId == id) return Success(DeviceActive());
      await _local.markReplaced();
      return Success(DeviceReplaced(manifest.activeSince));
    } catch (e) {
      return Success(DeviceUnknown('$e'));
    }
  }

  @override
  ResultVoid publishIfChanged() => _guard(() async {
        if (await _local.publishedFingerprint() == await _localFingerprint()) return;
        final id = await _requireDeviceId();
        final existing = await _remote.read();
        // Only the active phone speaks for the account.
        if (existing != null && existing.manifest.entity.activeDeviceId != id) {
          await _local.markReplaced();
          return;
        }
        await _write(existing, activeDeviceId: id, activeSince: existing?.manifest.entity.activeSince ?? _now());
      });

  /// What this phone would publish; equal to the last publish means there
  /// is nothing to send.
  Future<String> _localFingerprint() async =>
      AccountLocalDataSource.fingerprint(await _local.importSheet(), await _local.appSheet(), await _local.categories());

  @override
  Future<bool> wasReplacedInBackground() => _local.replaced();

  /// Writes this phone's view of the account over [existing], keeping what
  /// this phone does not know (e.g. a sheet linked only on another phone).
  Future<void> _write(
    ({AccountManifestModel manifest, String fileId})? existing, {
    required String activeDeviceId,
    required DateTime activeSince,
  }) async {
    final importSheet = await _local.importSheet() ?? existing?.manifest.entity.importSheet;
    final appSheet = await _local.appSheet() ?? existing?.manifest.entity.appSheet;
    final categories = await _local.categories();
    final manifest = AccountManifest(
      activeDeviceId: activeDeviceId,
      activeSince: activeSince,
      importSheet: importSheet,
      appSheet: appSheet,
      categories: categories,
      updatedAt: _now(),
    );
    await _remote.write(AccountManifestModel(manifest), existingFileId: existing?.fileId);
    await _local.savePublishedFingerprint(await _localFingerprint());
  }

  ResultFuture<T> _guard<T>(Future<T> Function() body) async {
    try {
      return Success(await body());
    } on StateError catch (e) {
      return Error(DriveFailure(e.message));
    } catch (e) {
      return Error(DriveFailure('$e'));
    }
  }
}
