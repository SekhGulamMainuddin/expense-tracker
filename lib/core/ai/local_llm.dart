import 'package:expense_tracker/core/error/result.dart';

/// A language model that runs on the phone. Nothing sent to it leaves the
/// device; only the one-time model download uses the network.
abstract interface class LocalLlm {
  /// Display name, e.g. "Gemma 4 E2B".
  String get name;

  /// Approximate download size, for the user to decide before downloading.
  String get downloadSize;

  Future<bool> isInstalled();

  /// Downloads the model once. [onProgress] gets 0–100.
  ResultVoid install({required void Function(int percent) onProgress});

  /// Runs one prompt and returns the whole answer. Calls are queued, never
  /// run in parallel: the phone holds one copy of the model in memory.
  ResultFuture<String> generate({required String system, required String prompt});

  /// Frees the model's memory. The next [generate] loads it again.
  Future<void> release();
}
