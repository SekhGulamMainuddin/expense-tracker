/// Text conventions of the Expenditure sheet.
abstract final class SheetText {
  static const monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  static final RegExp _yearTab = RegExp(r'^\s*(\d{4})\s+Expenditure\s*$', caseSensitive: false);

  static String yearTabTitle(int year) => '$year Expenditure';

  /// The year of a tab titled like "2026 Expenditure", else `null`.
  static int? yearOfTab(String title) {
    final m = _yearTab.firstMatch(title);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// 1-12 for "December", "dec", "Sept", or `null`.
  static int? parseMonth(String? text) {
    if (text == null) return null;
    final t = text.trim().toLowerCase().replaceAll('.', '');
    if (t.length < 3) return null;
    for (var i = 0; i < 12; i++) {
      if (monthNames[i].toLowerCase().startsWith(t)) return i + 1;
    }
    return null;
  }

  static String ordinal(int day) {
    if (day % 100 >= 11 && day % 100 <= 13) return '${day}th';
    return switch (day % 10) {
      1 => '${day}st',
      2 => '${day}nd',
      3 => '${day}rd',
      _ => '${day}th',
    };
  }

  /// "12th December".
  static String dayLabel(DateTime date) => '${ordinal(date.day)} ${monthNames[date.month - 1]}';

  static final RegExp _dayLabel = RegExp(r'^(\d{1,2})\s*(st|nd|rd|th)?\s+([A-Za-z]+)\.?$', caseSensitive: false);
  static final RegExp _firstNumber = RegExp(r'\d{1,2}');

  /// Day of month from "12th December", "31st  January", "10th December ",
  /// "7th Febraury".
  /// `null` for ranges such as "25th - 29th July" and other free text.
  static int? parseDay(String? label) {
    if (label == null) return null;
    // The month word is not checked: the month comes from the block, and
    // hand-typed labels misspell it ("7th Febraury").
    final m = _dayLabel.firstMatch(label.trim().replaceAll(RegExp(r'\s+'), ' '));
    if (m == null) return null;
    final day = int.parse(m.group(1)!);
    return day >= 1 && day <= 31 ? day : null;
  }

  /// Position used to keep days in order, also for labels [parseDay]
  /// cannot read ("25th - 29th July" sorts as 25).
  static int sortKeyOfDay(String label) {
    final m = _firstNumber.firstMatch(label);
    return m == null ? 0 : int.parse(m.group(0)!);
  }

  static final RegExp _numbered = RegExp(r'^\s*(\d{1,3})\s*[.,)]\s*(.*)$', dotAll: true);

  /// Splits "3. Dinner", "1.Lunch", "4, Daily Use Things" into number and
  /// description. Unnumbered text returns a `null` number.
  static ({int? number, String description}) splitItem(String text) {
    final m = _numbered.firstMatch(text);
    if (m == null) return (number: null, description: text.trim());
    return (number: int.parse(m.group(1)!), description: m.group(2)!.trim());
  }

  /// Replaces the number of a numbered item, keeping the rest exactly.
  static String renumber(String text, int number) {
    final m = _numbered.firstMatch(text);
    if (m == null) return text;
    final prefixEnd = text.indexOf(m.group(1)!) + m.group(1)!.length;
    return '$number${text.substring(prefixEnd)}';
  }

  static String item(int number, String description) => '$number. $description';

  /// Lower-case, single-spaced: the key for category rules.
  static String normalize(String description) =>
      description.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static double? parseAmount(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      final cleaned = value.replaceAll(RegExp(r'[₹,\s]'), '');
      return double.tryParse(cleaned);
    }
    return null;
  }

  /// What the sync compares to notice a change on either side.
  /// What a row says, for spotting changes. [category] is the app sheet's
  /// Category column; without one (the user's own sheet) the fingerprint is
  /// the same as before that column existed.
  static String fingerprint(DateTime date, String description, double amount, {String? category}) {
    final base = '${date.year}-${date.month}-${date.day}|${description.trim()}|${amount.toStringAsFixed(2)}';
    final c = category == null ? '' : normalize(category);
    return c.isEmpty ? base : '$base|$c';
  }

  /// "Food & Drinks › Snacks", as the Category column shows it.
  static String categoryPath(String title, String? parentTitle) =>
      parentTitle == null ? title : '$parentTitle $categorySeparator $title';

  static const categorySeparator = '›';

  /// ("Food & Drinks", "Snacks") from a typed path; also accepts ">" and
  /// "|" since a keyboard has no "›". Null for an empty cell.
  static ({String parent, String? child})? parseCategoryPath(String? text) {
    final parts = (text ?? '').split(RegExp(r'\s*[›>|]\s*')).map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    return (parent: parts.first, child: parts.length > 1 ? parts.sublist(1).join(' ') : null);
  }
}
