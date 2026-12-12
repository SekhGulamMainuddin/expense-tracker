import 'package:expense_tracker/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

/// Gets a Drive access token in the background job, where there is no UI
/// and no Firebase session.
///
/// The app's normal path (`attemptLightweightAuthentication`) needs an
/// Activity on Android and fails here. Asking the platform for tokens
/// without a prompt works without one, but only names the account through
/// the platform interface, hence the direct call. If Drive access was revoked
/// the platform returns no token and the run is skipped; it never prompts.
class BackgroundDriveToken {
  BackgroundDriveToken(this._accountEmail);

  final String _accountEmail;
  Future<void>? _initialized;
  String? _cached;

  Future<String?> get() async {
    if (_cached != null) return _cached;
    await (_initialized ??= GoogleSignIn.instance.initialize());
    final tokens = await GoogleSignInPlatform.instance.clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters(
        request: AuthorizationRequestDetails(
          scopes: const [AuthRepositoryImpl.driveScope],
          userId: null,
          email: _accountEmail,
          promptIfUnauthorized: false,
        ),
      ),
    );
    return _cached = tokens?.accessToken;
  }
}
