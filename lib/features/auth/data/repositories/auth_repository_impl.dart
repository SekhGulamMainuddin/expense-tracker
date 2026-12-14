import 'package:expense_tracker/core/error/result.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

import '../../domain/auth_repository.dart';

class AuthRepositoryImpl implements AuthRepository {
  AuthRepositoryImpl({
    required FirebaseAuth firebaseAuth,
    required GoogleSignIn googleSignIn,
  }) : _firebaseAuth = firebaseAuth,
       _googleSignIn = googleSignIn;

  final FirebaseAuth _firebaseAuth;
  final GoogleSignIn _googleSignIn;

  static const driveScope = 'https://www.googleapis.com/auth/drive.appdata';
  static const sheetsScope = 'https://www.googleapis.com/auth/spreadsheets';

  @override
  String? get currentUserEmail => _firebaseAuth.currentUser?.email;

  @override
  Stream<User?> get authStateChanges => _firebaseAuth.authStateChanges();

  /// Asks the platform for a token for [scope] on the signed-in account,
  /// named by its email. Unlike `attemptLightweightAuthentication`, this
  /// needs no account object, so on Android it never shows Credential
  /// Manager's "Signing you in as …" sheet on every app start. With
  /// [prompt] it shows the consent screen when the scope is not granted yet.
  Future<String?> _authorize(String scope, {required bool prompt}) async {
    final email = _firebaseAuth.currentUser?.email;
    if (email == null) return null;
    final tokens = await GoogleSignInPlatform.instance.clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters(
        request: AuthorizationRequestDetails(
          scopes: [scope],
          userId: null,
          email: email,
          promptIfUnauthorized: prompt,
        ),
      ),
    );
    final token = tokens?.accessToken;
    return (token == null || token.isEmpty) ? null : token;
  }

  @override
  ResultFuture<UserCredential> signInWithGoogle() async {
    try {
      final account = await _googleSignIn.authenticate();
      final auth = account.authentication;

      final AuthCredential credential = GoogleAuthProvider.credential(
        idToken: auth.idToken,
      );

      final userCredential = await _firebaseAuth.signInWithCredential(
        credential,
      );
      return Success(userCredential);
    } on FirebaseAuthException catch (e) {
      return Error(AuthFailure(e.message ?? 'Authentication failed'));
    } catch (e) {
      return Error(UnexpectedFailure(e.toString()));
    }
  }

  @override
  ResultVoid requestDrivePermission() => _requestScope(driveScope);

  @override
  ResultVoid requestSheetsPermission() => _requestScope(sheetsScope);

  @override
  Future<String?> getSheetsAccessToken() => _tokenFor(sheetsScope);

  ResultVoid _requestScope(String scope) async {
    try {
      if (_firebaseAuth.currentUser?.email == null) {
        return Error(AuthFailure('Not signed in with Google'));
      }
      final token = await _authorize(scope, prompt: true);
      return token != null ? const Success(null) : Error(AuthFailure('Permission denied'));
    } catch (e) {
      return Error(UnexpectedFailure(e.toString()));
    }
  }

  @override
  Future<bool> isDrivePermissionGranted() async => await _tokenFor(driveScope) != null;

  @override
  Future<String?> getDriveAccessToken() => _tokenFor(driveScope);

  Future<String?> _tokenFor(String scope) async {
    try {
      return await _authorize(scope, prompt: false);
    } catch (_) {
      return null;
    }
  }

  @override
  ResultVoid signOut() async {
    try {
      await Future.wait([_firebaseAuth.signOut(), _googleSignIn.disconnect()]);
      return const Success(null);
    } catch (e) {
      return Error(UnexpectedFailure(e.toString()));
    }
  }
}
