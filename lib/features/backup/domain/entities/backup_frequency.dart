/// How often the automatic Drive backup runs, mirroring WhatsApp's options.
enum BackupFrequency {
  daily(Duration(days: 1)),
  weekly(Duration(days: 7)),
  monthly(Duration(days: 30)),

  /// Only when the user taps "Back up now".
  manual(null);

  const BackupFrequency(this.interval);

  /// Time between automatic backups; `null` means never automatic.
  final Duration? interval;

  /// The background job wakes on its own schedule, which the OS may shift by
  /// a few hours. Without this slack a "daily" backup taken at 09:00 would not
  /// be due again until a wake-up after 09:00 the next day, so one late
  /// wake-up would skip a whole day.
  static const Duration _slack = Duration(hours: 3);

  bool isDue({required DateTime? lastSuccessAt, required DateTime now}) {
    final interval = this.interval;
    if (interval == null) return false;
    if (lastSuccessAt == null) return true;
    return now.difference(lastSuccessAt) >= interval - _slack;
  }

  static BackupFrequency fromName(String? name) => BackupFrequency.values
      .firstWhere((f) => f.name == name, orElse: () => BackupFrequency.daily);
}
