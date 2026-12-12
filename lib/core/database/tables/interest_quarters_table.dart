import 'package:drift/drift.dart';

/// One calendar quarter of bank interest: credited on the quarter's last
/// day, then removed from the account ("settled") and recorded here.
@DataClassName('InterestQuarterRow')
class InterestQuarters extends Table {
  /// "2026-Q4".
  TextColumn get key => text()();

  IntColumn get year => integer()();

  /// 1–4.
  IntColumn get quarter => integer()();

  /// Amount settled; `null` while pending.
  RealColumn get amount => real().nullable()();

  DateTimeColumn get settledAt => dateTime().nullable()();

  /// Day reminders start (the due date, or later after "Bank delayed").
  DateTimeColumn get remindFrom => dateTime()();

  IntColumn get delays => integer().withDefault(const Constant(0))();

  /// Whether the settled amount is written to the linked sheet.
  BoolColumn get inSheet => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {key};
}
