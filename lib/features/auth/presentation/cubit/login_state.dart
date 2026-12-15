sealed class LoginState {}

final class LoginInitial extends LoginState {}

final class LoginLoading extends LoginState {}

/// Bringing the Drive backup to this phone.
final class LoginRestoring extends LoginState {}

/// Syncing with the linked Google Sheet, straight after sign-in.
final class LoginSyncingSheet extends LoginState {
  LoginSyncingSheet(this.sheetTitle);

  final String sheetTitle;
}

final class LoginSuccess extends LoginState {}

final class LoginFailure extends LoginState {
  final String errorMessage;

  LoginFailure(this.errorMessage);
}
