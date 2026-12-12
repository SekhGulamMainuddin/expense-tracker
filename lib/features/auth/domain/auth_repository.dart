import 'package:firebase_auth/firebase_auth.dart';
import 'package:expense_tracker/core/error/result.dart';

abstract interface class AuthRepository {
  ResultFuture<UserCredential> signInWithGoogle();
  ResultVoid signOut();
  ResultVoid requestDrivePermission();
  Future<bool> isDrivePermissionGranted();
  Future<String?> getDriveAccessToken();

  /// Asks for Google Sheets access on top of what was granted at sign-in.
  ResultVoid requestSheetsPermission();

  /// A token for the Sheets scope, or `null` if not granted.
  Future<String?> getSheetsAccessToken();

  /// Email of the signed-in Google account, or `null` when signed out.
  String? get currentUserEmail;
  Stream<User?> get authStateChanges;
}
