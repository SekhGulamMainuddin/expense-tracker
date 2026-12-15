import 'package:expense_tracker/core/error/result.dart';

abstract interface class DeleteAccountRepository {
  /// Deletes the Drive backup, then everything on this phone, then signs out.
  ResultVoid deleteAccount();

  /// Clears everything on this phone and signs out, leaving Drive and the
  /// sheet alone: used when another phone has taken over the account.
  ResultVoid wipeThisDevice();
}
