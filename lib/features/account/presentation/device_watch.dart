import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/navigation/app_router.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/auth/presentation/screens/login_screen.dart';
import 'package:expense_tracker/features/profile/domain/repositories/delete_account_repository.dart';

import '../data/device_gate.dart';
import '../data/device_id_source.dart';

/// Runs the single-device check at the right moments (app start, back to
/// the foreground, internet back after being offline) and, when another
/// phone has taken over, clears this one and returns to sign-in.
abstract final class DeviceWatch {
  static StreamSubscription<void>? _replaced;
  static StreamSubscription<List<ConnectivityResult>>? _network;
  static bool _wiping = false;

  static bool get _signedIn =>
      getIt.isRegistered<AuthRepository>() && getIt<AuthRepository>().currentUserEmail != null;

  /// After the services are (re)built: the gate is a new instance then.
  static void start() {
    unawaited(getIt<DeviceIdSource>().id()); // Saved for the background job.
    _replaced?.cancel();
    _replaced = getIt<DeviceGate>().replaced.listen((_) => _signOutReplaced());
    _network ??= Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      // The first request once the internet is back.
      if (online && _signedIn && getIt<DeviceGate>().unsettled) unawaited(getIt<DeviceGate>().check());
    });
    if (_signedIn) unawaited(getIt<DeviceGate>().check());
  }

  static void onAppResumed() {
    if (_signedIn) unawaited(getIt<DeviceGate>().check(force: true));
  }

  static Future<void> _signOutReplaced() async {
    if (_wiping) return;
    _wiping = true;
    try {
      // Captured before the wipe replaces every singleton.
      await getIt<DeleteAccountRepository>().wipeThisDevice();
    } finally {
      _wiping = false;
      start();
    }
    AppRouter.router.go(Uri(path: LoginScreen.routeName, queryParameters: {LoginScreen.replacedParam: '1'}).toString());
  }
}
