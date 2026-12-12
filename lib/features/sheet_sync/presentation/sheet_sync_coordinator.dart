import 'dart:async';
import 'dart:math';

import '../domain/repositories/sheet_sync_repository.dart';

/// Keeps the linked sheet up to date while the app runs: a few seconds after
/// any expense changes (batching quick edits into one sync), and whenever
/// the app comes back to the foreground (to pick up edits made in the
/// sheet). Failures back off from 1 to 30 minutes; the changes stay queued
/// meanwhile, and the background job also retries them.
class SheetSyncCoordinator {
  SheetSyncCoordinator(this._repository, {this.debounce = const Duration(seconds: 3)});

  final SheetSyncRepository _repository;
  final Duration debounce;

  StreamSubscription<int>? _pending;
  Timer? _timer;
  bool _running = false;
  bool _runAgain = false;
  int _failures = 0;
  DateTime? _retryAfter;

  void start() {
    _pending ??= _repository.watchPendingChanges().listen(
      (count) {
        if (count > 0) _schedule(debounce);
      },
      onError: (_) {}, // The database was closed (restore); restarted after.
    );
  }

  void onAppResumed() => _schedule(Duration.zero);

  void _schedule(Duration delay) {
    final retryAfter = _retryAfter;
    if (retryAfter != null) {
      final wait = retryAfter.difference(DateTime.now());
      if (wait > delay) delay = wait;
    }
    _timer?.cancel();
    _timer = Timer(delay, _run);
  }

  Future<void> _run() async {
    if (_running) {
      _runAgain = true;
      return;
    }
    _running = true;
    final result = await _repository.sync();
    _running = false;

    if (result.isFailure) {
      _failures++;
      final backoff = Duration(minutes: min(30, 1 << min(_failures - 1, 5)));
      _retryAfter = DateTime.now().add(backoff);
      _schedule(backoff);
    } else {
      _failures = 0;
      _retryAfter = null;
      if (_runAgain) _schedule(debounce);
    }
    _runAgain = false;
  }

  Future<void> stop() async {
    _timer?.cancel();
    await _pending?.cancel();
    _pending = null;
  }
}
