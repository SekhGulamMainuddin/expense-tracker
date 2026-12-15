import 'package:firebase_app_installations/firebase_app_installations.dart';

import 'datasources/account_local_data_source.dart';

/// This install's identity: the Firebase Installation ID. It stays the same
/// for the life of the install and changes on reinstall or "clear data",
/// which is exactly when this phone should count as a new device.
class DeviceIdSource {
  DeviceIdSource(this._local);

  final AccountLocalDataSource _local;
  String? _cached;

  /// Asks Firebase (which works offline once the id exists) and saves a
  /// copy for the background job, which runs without Firebase.
  Future<String?> id() async {
    if (_cached != null) return _cached;
    try {
      final id = await FirebaseInstallations.instance.getId();
      await _local.saveDeviceId(id);
      return _cached = id;
    } catch (_) {
      return _cached = await _local.deviceId();
    }
  }
}
