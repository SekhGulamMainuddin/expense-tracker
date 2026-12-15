import 'dart:convert';

import 'package:expense_tracker/core/ai/local_llm.dart';
import 'package:expense_tracker/core/error/result.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../../domain/repositories/category_cleanup_repository.dart';

/// Asks the on-device model, in small JSON-only prompts, and keeps only
/// answers that make sense: ids that exist, dates that parse, amounts above
/// zero. A small model gets things wrong; what it invents is dropped here,
/// and what is left is still only a suggestion the user approves.
class CleanupAssistantImpl implements CleanupAssistant {
  CleanupAssistantImpl(this._llm);

  final LocalLlm _llm;

  /// Descriptions per prompt: keeps prompt plus answer far inside the
  /// model's context, and each answer short enough to stay well-formed.
  static const batchSize = 25;

  static const _system =
      'You organise a personal expense tracker. Answer with JSON only: no prose, no code fences. '
      'Use only the numeric ids you are given. When unsure, leave the item out.';

  @override
  ResultFuture<List<MergeSuggestion>> suggestMerges(
    List<CleanupCategory> categories,
    List<DescriptionUsage> usage,
  ) async {
    if (categories.length < 2) return const Success([]);
    final byId = {for (final c in categories) c.id: c};
    final samples = <int, List<String>>{};
    for (final u in usage) {
      final list = samples.putIfAbsent(u.categoryId, () => []);
      if (list.length < 3) list.add(u.example);
    }
    final lines = [
      for (final c in categories)
        '${c.id}: ${_path(c, byId)} (${c.expenseCount} expenses'
            '${samples[c.id] == null ? '' : '; e.g. ${samples[c.id]!.join(', ')}'})',
    ];
    final prompt = 'Categories ("Parent > Child" is a subcategory):\n${lines.join('\n')}\n\n'
        'Find categories that mean the same thing: duplicates, spelling or plural variants, or one being '
        'a needless split of another. Do not merge things that are only related (Food and Groceries may '
        'both stay). Prefer keeping the one with more expenses.\n'
        'Reply as a JSON array: [{"from":[ids to remove],"into":id to keep,"reason":"few words"}]. '
        'Reply [] if nothing should merge.';

    final answer = await _llm.generate(system: _system, prompt: prompt);
    return answer.fold(
      (text) {
        final result = <MergeSuggestion>[];
        // Several categories may go into the same one, but no category may
        // be both kept by one suggestion and removed by another.
        final removed = <int>{};
        final kept = <int>{};
        for (final item in _list(text)) {
          final into = _int(item['into']);
          if (into == null || !byId.containsKey(into) || removed.contains(into)) continue;
          final from = [
            for (final f in (item['from'] is List ? item['from'] as List : const [])) ?_int(f),
          ].where((id) => id != into && byId.containsKey(id) && !removed.contains(id) && !kept.contains(id)).toSet().toList();
          // A category cannot be merged into its own subcategory.
          if (from.isEmpty || from.contains(byId[into]!.parentId)) continue;
          removed.addAll(from);
          kept.add(into);
          result.add(MergeSuggestion(fromIds: from, intoId: into, reason: _text(item['reason'])));
        }
        return Success(result);
      },
      Error.new,
    );
  }

  @override
  ResultFuture<List<CategoryAssignment>> suggestCategories(
    List<DescriptionUsage> usage,
    List<CleanupCategory> categories,
  ) async {
    final byId = {for (final c in categories) c.id: c};
    final menu = [for (final c in categories) '${c.id}: ${_path(c, byId)}'].join('\n');
    final result = <CategoryAssignment>[];

    for (var start = 0; start < usage.length; start += batchSize) {
      final batch = usage.skip(start).take(batchSize).toList();
      final lines = [
        for (var i = 0; i < batch.length; i++) '${i + 1}. "${batch[i].example}" (now: ${_path(byId[batch[i].categoryId], byId)})',
      ];
      final prompt = 'Categories:\n$menu\n\nExpense descriptions:\n${lines.join('\n')}\n\n'
          'Pick the best category id for each description. Prefer a subcategory when one fits. '
          'Leave out descriptions you cannot place confidently.\n'
          'Reply as a JSON array: [{"n":description number,"category":id}].';
      final answer = await _llm.generate(system: _system, prompt: prompt);
      if (answer case Error(:final failure)) return Error(failure);
      for (final item in _list(answer.dataOrNull!)) {
        final n = _int(item['n']);
        final to = _int(item['category']);
        if (n == null || n < 1 || n > batch.length || to == null || !byId.containsKey(to)) continue;
        final u = batch[n - 1];
        if (u.categoryId == to) continue;
        result.add(CategoryAssignment(
          key: u.key,
          example: u.example,
          fromCategoryId: u.categoryId,
          toCategoryId: to,
          count: u.count,
        ));
      }
    }
    return Success(result);
  }

  @override
  ResultFuture<List<RowFixSuggestion>> suggestRowFixes(
    List<UnreadableSheetRow> rows,
    List<CleanupCategory> categories,
  ) async {
    final byId = {for (final c in categories) c.id: c};
    final menu = [for (final c in categories) '${c.id}: ${_path(c, byId)}'].join('\n');
    final result = <RowFixSuggestion>[];

    for (final row in rows) {
      // Total lines are never expenses: no need to ask.
      if (row.isTotalLine) {
        result.add(RowFixSuggestion(row: row, fix: null, reason: 'A total line, not an expense'));
        continue;
      }
      final prompt = 'A row from a hand-kept expense sheet could not be read.\n'
          'Year: ${row.year}. Month cell: "${row.monthLabel}". Date cell: "${row.dayLabel}". '
          'Description cell: "${row.rawText}". Amount cell: ${row.amount ?? 'empty'}. Problem: ${row.problem}.\n\n'
          'Categories:\n$menu\n\n'
          'If it is one real expense, give a single date (for a date range, its first day), the description '
          'without the leading number, the amount, and the best category id. If it is a total or summary '
          'of other rows, or has no amount, reply with "skip".\n'
          'Reply as JSON: {"action":"import"|"skip","date":"YYYY-MM-DD","description":"...","amount":number,'
          '"category":id,"reason":"few words"}';
      final answer = await _llm.generate(system: _system, prompt: prompt);
      if (answer case Error(:final failure)) return Error(failure);
      result.add(_rowFix(row, _object(answer.dataOrNull!), byId));
    }
    return Success(result);
  }

  static RowFixSuggestion _rowFix(UnreadableSheetRow row, Map<String, Object?>? item, Map<int, CleanupCategory> byId) {
    if (item == null) return RowFixSuggestion(row: row, fix: null, reason: 'The AI gave no usable answer');
    final reason = _text(item['reason']);
    if (item['action'] != 'import') return RowFixSuggestion(row: row, fix: null, reason: reason);

    final date = DateTime.tryParse('${item['date']}');
    final amount = _double(item['amount']) ?? row.amount;
    final category = _int(item['category']);
    final description = _text(item['description']).isEmpty ? row.description : _text(item['description']);
    // A date outside the tab's year, or an amount the row does not have,
    // is the model guessing.
    if (date == null || date.year != row.year || amount == null || amount <= 0 || description.isEmpty) {
      return RowFixSuggestion(row: row, fix: null, reason: 'The AI could not read it reliably');
    }
    return RowFixSuggestion(
      row: row,
      fix: RowFix(
        date: DateTime(date.year, date.month, date.day),
        description: description,
        amount: amount,
        categoryId: byId.containsKey(category) ? category : null,
      ),
      reason: reason,
    );
  }

  static String _path(CleanupCategory? c, Map<int, CleanupCategory> byId) {
    if (c == null) return '?';
    final parent = c.parentId == null ? null : byId[c.parentId];
    return parent == null ? c.title : '${parent.title} > ${c.title}';
  }

  /// The JSON in a model answer: tolerates code fences and text around it.
  static Object? _json(String text, String open, String close) {
    final start = text.indexOf(open);
    final end = text.lastIndexOf(close);
    if (start == -1 || end <= start) return null;
    try {
      return jsonDecode(text.substring(start, end + 1));
    } on FormatException {
      return null;
    }
  }

  static List<Map<String, Object?>> _list(String text) => [
        for (final item in (_json(text, '[', ']') as List?) ?? const [])
          if (item is Map) item.cast<String, Object?>(),
      ];

  static Map<String, Object?>? _object(String text) =>
      switch (_json(text, '{', '}')) { final Map<dynamic, dynamic> m => m.cast<String, Object?>(), _ => null };

  static int? _int(Object? v) => switch (v) { int() => v, num() => v.toInt(), String() => int.tryParse(v.trim()), _ => null };

  static double? _double(Object? v) =>
      switch (v) { num() => v.toDouble(), String() => double.tryParse(v.replaceAll(RegExp(r'[₹,\s]'), '')), _ => null };

  static String _text(Object? v) => v is String ? v.trim() : '';
}
