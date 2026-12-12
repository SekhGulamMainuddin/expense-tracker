/// A calendar quarter. Banks credit savings interest on its last day.
class Quarter implements Comparable<Quarter> {
  const Quarter(this.year, this.number) : assert(number >= 1 && number <= 4);

  factory Quarter.of(DateTime date) => Quarter(date.year, (date.month - 1) ~/ 3 + 1);

  /// From "2026-Q4".
  static Quarter? parseKey(String? key) {
    final m = RegExp(r'^(\d{4})-Q([1-4])$').firstMatch(key ?? '');
    return m == null ? null : Quarter(int.parse(m.group(1)!), int.parse(m.group(2)!));
  }

  final int year;
  final int number;

  String get key => '$year-Q$number';

  /// Last day of the quarter: 31 Mar, 30 Jun, 30 Sep, 31 Dec.
  DateTime get dueDate => DateTime(year, number * 3 + 1, 0);

  Quarter get next => number == 4 ? Quarter(year + 1, 1) : Quarter(year, number + 1);

  /// As the "Credit Interest Payment" tab writes it.
  String get sheetLabel => const ['Jan - March', 'April - June', 'July - Sept', 'Oct - Dec'][number - 1];

  /// "Oct – Dec 2026".
  String get label => '${const ['Jan – Mar', 'Apr – Jun', 'Jul – Sep', 'Oct – Dec'][number - 1]} $year';

  /// Local notification id, unique per quarter.
  int get notificationId => 70000 + (year % 1000) * 4 + number;

  @override
  int compareTo(Quarter other) => year != other.year ? year.compareTo(other.year) : number.compareTo(other.number);

  bool operator <(Quarter o) => compareTo(o) < 0;
  bool operator <=(Quarter o) => compareTo(o) <= 0;

  @override
  bool operator ==(Object other) => other is Quarter && other.year == year && other.number == number;

  @override
  int get hashCode => Object.hash(year, number);

  @override
  String toString() => key;
}

/// Where a quarter stands.
enum InterestStatus {
  /// Before the credit date.
  upcoming,

  /// Credited and not yet removed: reminders run daily.
  due,

  /// The bank has not credited it yet; reminders resume on [InterestQuarter.remindFrom].
  delayed,

  settled,
}

class InterestQuarter {
  const InterestQuarter({
    required this.quarter,
    required this.remindFrom,
    this.amount,
    this.settledAt,
    this.delays = 0,
    this.inSheet = false,
  });

  /// A newly tracked quarter: reminders start on its credit date.
  factory InterestQuarter.pending(Quarter quarter) => InterestQuarter(quarter: quarter, remindFrom: quarter.dueDate);

  final Quarter quarter;
  final double? amount;
  final DateTime? settledAt;

  /// The day reminders (re)start.
  final DateTime remindFrom;
  final int delays;

  /// The settled amount is in the linked sheet.
  final bool inSheet;

  bool get isSettled => settledAt != null;

  InterestStatus statusOn(DateTime now) {
    if (isSettled) return InterestStatus.settled;
    final today = DateTime(now.year, now.month, now.day);
    if (today.isBefore(quarter.dueDate)) return InterestStatus.upcoming;
    if (delays > 0 && today.isBefore(remindFrom)) return InterestStatus.delayed;
    return InterestStatus.due;
  }

  InterestQuarter copyWith({
    double? amount,
    DateTime? settledAt,
    DateTime? remindFrom,
    int? delays,
    bool? inSheet,
  }) =>
      InterestQuarter(
        quarter: quarter,
        amount: amount ?? this.amount,
        settledAt: settledAt ?? this.settledAt,
        remindFrom: remindFrom ?? this.remindFrom,
        delays: delays ?? this.delays,
        inSheet: inSheet ?? this.inSheet,
      );
}

/// A daily reminder to schedule, repeating at the same time from [firstAt]
/// until it is cancelled (settled, or rescheduled after "Bank delayed").
class PlannedReminder {
  const PlannedReminder({required this.quarter, required this.firstAt});

  final Quarter quarter;
  final DateTime firstAt;

  @override
  bool operator ==(Object other) => other is PlannedReminder && other.quarter == quarter && other.firstAt == firstAt;

  @override
  int get hashCode => Object.hash(quarter, firstAt);

  @override
  String toString() => 'Reminder(${quarter.key} from $firstAt)';
}

/// The rules for when to remind. Pure, so the whole schedule is testable.
abstract final class InterestSchedule {
  static const int reminderHour = 10;
  static const Duration delayStep = Duration(days: 7);

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static DateTime _at(DateTime day) => DateTime(day.year, day.month, day.day, reminderHour);

  /// Quarters to start tracking: every quarter after the latest one known,
  /// up to the current one (tracked from its first day, so its reminder can
  /// be scheduled ahead). With nothing known yet, just the current quarter.
  static List<Quarter> missing(Iterable<InterestQuarter> known, DateTime now) {
    final current = Quarter.of(now);
    if (known.isEmpty) return [current];
    final latest = known.map((q) => q.quarter).reduce((a, b) => a < b ? b : a);
    return [for (var q = latest.next; q <= current; q = q.next) q];
  }

  /// Daily reminders for every unsettled quarter, starting on its
  /// reminder day at [reminderHour], or at the next [reminderHour] if that
  /// moment has passed.
  static List<PlannedReminder> plan(Iterable<InterestQuarter> quarters, DateTime now) {
    final reminders = <PlannedReminder>[];
    for (final q in quarters.where((q) => !q.isSettled)) {
      var first = _at(q.remindFrom);
      if (!first.isAfter(now)) {
        final today = _at(now);
        first = today.isAfter(now) ? today : _at(_day(now).add(const Duration(days: 1)));
      }
      reminders.add(PlannedReminder(quarter: q.quarter, firstAt: first));
    }
    reminders.sort((a, b) => a.quarter.compareTo(b.quarter));
    return reminders;
  }

  /// "Bank delayed": reminders pause for a week from today, or from the
  /// already-postponed day if that is later (pressing it twice adds two
  /// weeks, as the bank is late twice).
  static InterestQuarter delay(InterestQuarter q, DateTime now) {
    final from = _day(now).isAfter(q.remindFrom) ? _day(now) : _day(q.remindFrom);
    return q.copyWith(remindFrom: from.add(delayStep), delays: q.delays + 1);
  }
}
