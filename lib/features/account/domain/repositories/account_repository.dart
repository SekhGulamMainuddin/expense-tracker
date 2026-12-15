import 'package:expense_tracker/core/error/result.dart';

import '../entities/account_manifest.dart';

/// The account manifest on Drive and single-device sign-in.
abstract interface class AccountRepository {
  /// The manifest, or null when the account has none yet.
  ResultFuture<AccountManifest?> read();

  /// Makes this phone the active one (right after sign-in, after any
  /// restore) and publishes this phone's sheets and categories. Any other
  /// phone signs itself out the next time it checks.
  ResultVoid claimThisDevice();

  /// Compares the manifest's active phone with this one. Accounts with no
  /// manifest yet (installs from before it existed) are claimed.
  ResultFuture<DeviceCheck> check();

  /// Writes this phone's sheets and categories to the manifest when they
  /// changed since the last publish. Only the active phone writes; cheap
  /// (no network) when nothing changed.
  ResultVoid publishIfChanged();

  /// Set by the background job when it finds this phone was replaced, so
  /// the app signs out on its next start even when offline.
  Future<bool> wasReplacedInBackground();
}
