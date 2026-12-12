import 'package:expense_tracker/core/error/result.dart';

import '../entities/interest_quarter.dart';

/// Quarterly bank interest that must be removed from the account.
abstract interface class InterestRepository {
  /// Newest first.
  ResultFuture<List<InterestQuarter>> quarters();

  /// Starts tracking new quarters, exchanges settlements with the linked
  /// sheet's "Credit Interest Payment" tab (if there is one), and
  /// reschedules the reminders. Run when the app opens and by the
  /// background job.
  ResultVoid refresh();

  /// Records that [quarter]'s interest of [amount] was removed: stops its
  /// reminders and writes it to the sheet.
  ResultVoid settle(Quarter quarter, double amount);

  /// The bank has not credited it yet: pause reminders for a week.
  ResultVoid delay(Quarter quarter);

  /// Asks for notification permission the first time only.
  ResultVoid requestPermissionOnce();
}
