import 'package:firebase_auth/firebase_auth.dart';
import 'package:expense_tracker/core/error/result.dart';

abstract interface class AuthRepository {
  ResultFuture<UserCredential> signInWithGoogle();
  ResultVoid signOut();
  ResultVoid requestDrivePermission();
  Future<bool> isDrivePermissionGranted();
  Future<String?> getDriveAccessToken();

  /// Email of the signed-in Google account, or `null` when signed out.
  String? get currentUserEmail;
  Stream<User?> get authStateChanges;
}
