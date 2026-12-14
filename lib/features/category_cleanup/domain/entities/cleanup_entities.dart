/// A category (a "type") or a subcategory (a "subtype", [parentId] set),
/// with what is filed under it directly.
class CleanupCategory {
  const CleanupCategory({
    required this.id,
    required this.title,
    required this.parentId,
    required this.icon,
    required this.color,
    required this.expenseCount,
    required this.totalAmount,
  });

  final int id;
  final String title;
  final int? parentId;
  final String icon;
  final int color;
  final int expenseCount;

  /// In the base currency (INR).
  final double totalAmount;

  bool get isTopLevel => parentId == null;
}

/// Every expense with the same description (compared case- and
/// space-insensitively) in one category: the unit that is moved together.
class DescriptionUsage {
  const DescriptionUsage({
    required this.key,
    required this.example,
    required this.categoryId,
    required this.count,
    required this.totalAmount,
  });

  /// Normalized description, as the sheet's category rules use it.
  final String key;

  /// The description as typed, for display.
  final String example;
  final int categoryId;
  final int count;
  final double totalAmount;
}

/// Move everything in [fromIds] into [intoId], then remove [fromIds].
class MergeSuggestion {
  const MergeSuggestion({required this.fromIds, required this.intoId, required this.reason});

  final List<int> fromIds;
  final int intoId;
  final String reason;
}

/// File the expenses described [key] (now in [fromCategoryId]) under
/// [toCategoryId].
class CategoryAssignment {
  const CategoryAssignment({
    required this.key,
    required this.example,
    required this.fromCategoryId,
    required this.toCategoryId,
    required this.count,
  });

  final String key;
  final String example;
  final int fromCategoryId;
  final int toCategoryId;
  final int count;
}

/// A sheet row the importer could not read, with what is around it.
class UnreadableSheetRow {
  const UnreadableSheetRow({
    required this.tab,
    required this.gridRow,
    required this.year,
    required this.monthLabel,
    required this.month,
    required this.dayLabel,
    required this.rawText,
    required this.description,
    required this.amount,
    required this.problem,
    required this.isTotalLine,
  });

  final String tab;

  /// 0-based row in the tab; [displayRow] is what Sheets shows.
  final int gridRow;
  final int year;
  final String monthLabel;

  /// 1–12, or null when the month label itself is unreadable.
  final int? month;
  final String dayLabel;

  /// The description cell as typed ("2. Flight Tickets").
  final String rawText;

  /// Without the item number ("Flight Tickets").
  final String description;
  final double? amount;
  final String problem;

  /// A total line ("Total 2025 Expenses"): never an expense of its own.
  final bool isTotalLine;

  int get displayRow => gridRow + 1;

  /// Identifies the row by content, so a decision about it survives rows
  /// being added above it.
  String get identity => '$tab|$monthLabel|$dayLabel|$rawText';
}

/// What an unreadable row should become.
class RowFix {
  const RowFix({required this.date, required this.description, required this.amount, required this.categoryId});

  final DateTime date;
  final String description;
  final double amount;

  /// Null until someone picks one: the AI may not know.
  final int? categoryId;

  RowFix copyWith({DateTime? date, String? description, double? amount, int? categoryId}) => RowFix(
        date: date ?? this.date,
        description: description ?? this.description,
        amount: amount ?? this.amount,
        categoryId: categoryId ?? this.categoryId,
      );
}

/// The AI's reading of an unreadable row: a [fix], or advice to leave it.
class RowFixSuggestion {
  const RowFixSuggestion({required this.row, required this.fix, required this.reason});

  final UnreadableSheetRow row;

  /// Null when the row should not become an expense (e.g. a total).
  final RowFix? fix;
  final String reason;
}
