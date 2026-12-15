import 'dart:async';

import '../domain/entities/account_manifest.dart';
import '../domain/repositories/account_repository.dart';

/// Whether this phone may still write for the account (Drive backup,
/// Google Sheet). Asks the account manifest once per app run and again
/// when asked to; every writer awaits [mayWrite] first, so a phone that was
/// replaced stops writing the moment it finds out, before it signs out.
class DeviceGate {
  DeviceGate(this._account, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final AccountRepository _account;
  final DateTime Function() _now;

  /// Re-checks on resume no more often than this.
  static const recheckAfter = Duration(minutes: 10);

  DeviceCheck? _last;
  DateTime? _lastAt;
  Future<DeviceCheck>? _running;
  final _replaced = StreamController<void>.broadcast();

  /// Fires once when this phone turns out to be replaced.
  Stream<void> get replaced => _replaced.stream;

  /// Nothing settled yet (offline so far): worth checking when the
  /// network comes back.
  bool get unsettled => _last == null || _last is DeviceUnknown;

  Future<DeviceCheck> check({bool force = false}) {
    final last = _last;
    if (last is DeviceReplaced) return Future.value(last);
    final fresh = _lastAt != null && _now().difference(_lastAt!) < recheckAfter;
    if (last is DeviceActive && (!force || fresh)) return Future.value(last);
    return _running ??= _run().whenComplete(() => _running = null);
  }

  Future<DeviceCheck> _run() async {
    final result = (await _account.check()).dataOrNull ?? DeviceUnknown('check failed');
    _last = result;
    _lastAt = _now();
    if (result is DeviceReplaced) _replaced.add(null);
    return result;
  }

  /// This phone just claimed the account (sign-in).
  void markActive() {
    _last = DeviceActive();
    _lastAt = _now();
  }

  /// Writes are refused only once this phone is known to be replaced. When
  /// the check cannot reach Drive (offline), the write needs the network
  /// too, and the first check that gets through stops the next one.
  Future<bool> mayWrite() async => (await check()) is! DeviceReplaced;
}
