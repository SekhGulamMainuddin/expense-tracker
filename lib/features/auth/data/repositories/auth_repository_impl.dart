import 'package:expense_tracker/core/error/result.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../domain/auth_repository.dart';

class AuthRepositoryImpl implements AuthRepository {
  AuthRepositoryImpl({
    required FirebaseAuth firebaseAuth,
    required GoogleSignIn googleSignIn,
  }) : _firebaseAuth = firebaseAuth,
       _googleSignIn = googleSignIn;

  final FirebaseAuth _firebaseAuth;
  final GoogleSignIn _googleSignIn;
  GoogleSignInAccount? _googleAccount;

  static const driveScope = 'https://www.googleapis.com/auth/drive.appdata';
  static const sheetsScope = 'https://www.googleapis.com/auth/spreadsheets';

  @override
  String? get currentUserEmail => _firebaseAuth.currentUser?.email;

  @override
  Stream<User?> get authStateChanges => _firebaseAuth.authStateChanges();

  /// Restore the cached Google account silently on app start so scope lookups
  /// work after a process restart.
  Future<GoogleSignInAccount?> _ensureAccount() async {
    if (_googleAccount != null) return _googleAccount;
    if (_firebaseAuth.currentUser == null) return null;
    try {
      _googleAccount = await _googleSignIn.attemptLightweightAuthentication();
    } catch (_) {
      _googleAccount = null;
    }
    return _googleAccount;
  }

  @override
  ResultFuture<UserCredential> signInWithGoogle() async {
    try {
      _googleAccount = await _googleSignIn.authenticate();
      final auth = _googleAccount!.authentication;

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
      final account = await _ensureAccount();
      if (account == null) {
        return Error(AuthFailure('Not signed in with Google'));
      }

      final existing = await account.authorizationClient.authorizationForScopes(
        [scope],
      );

      if (existing != null && existing.accessToken.isNotEmpty) {
        return const Success(null);
      }

      final result = await account.authorizationClient.authorizeScopes([
        scope,
      ]);

      if (result.accessToken.isNotEmpty) {
        return const Success(null);
      } else {
        return Error(AuthFailure('Permission denied'));
      }
    } catch (e) {
      return Error(UnexpectedFailure(e.toString()));
    }
  }

  @override
  Future<bool> isDrivePermissionGranted() async {
    final account = await _ensureAccount();
    if (account == null) return false;

    final authz = await account.authorizationClient.authorizationForScopes([
      driveScope,
    ]);

    return authz != null && authz.accessToken.isNotEmpty;
  }

  @override
  Future<String?> getDriveAccessToken() => _tokenFor(driveScope);

  Future<String?> _tokenFor(String scope) async {
    final account = await _ensureAccount();
    if (account == null) return null;

    final authz = await account.authorizationClient.authorizationForScopes([
      scope,
    ]);

    return authz?.accessToken;
  }

  @override
  ResultVoid signOut() async {
    try {
      _googleAccount = null;
      await Future.wait([_firebaseAuth.signOut(), _googleSignIn.disconnect()]);
      return const Success(null);
    } catch (e) {
      return Error(UnexpectedFailure(e.toString()));
    }
  }
}
