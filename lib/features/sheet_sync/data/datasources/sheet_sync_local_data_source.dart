import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';

import '../sheet/sheet_text.dart';

typedef SheetLink = ({String tab, String fingerprint, bool confirmed});

typedef SheetConnection = ({String spreadsheetId, String title, bool imported});

/// An app expense as the sheet shows it.
typedef AppExpense = ({int id, DateTime date, String description, double amount});

/// All database access of the sheet sync.
class SheetSyncLocalDataSource {
  SheetSyncLocalDataSource(this._db);

  final AppDatabase _db;

  // Linked-sheet settings travel with the Drive backup...
  static const _idKey = AppDatabase.sheetIdKey;
  static const _titleKey = 'sheet.title';
  static const _importedKey = 'sheet.imported';

  /// Unreadable rows the user chose to leave alone (see `UnreadableSheetRow.identity`).
  static const _ignoredRowsKey = 'sheet.ignoredRows';

  // ...per-device sync state does not.
  static const _device = '${AppDatabase.deviceStateKeyPrefix}sheet.';
  static const _lastSyncKey = '${_device}lastSyncAt';
  static const _lastErrorKey = '${_device}lastError';
  static const _skippedKey = '${_device}skipped';
  static const _lockKey = '${_device}lock';

  static const Duration lockTtl = Duration(minutes: 10);
  static const String uncategorizedTitle = 'Uncategorized';

  // ---------------------------------------------------------------------------
  // Connection
  // ---------------------------------------------------------------------------

  Future<SheetConnection?> getConnection() async {
    final id = await _db.keyValueStoreDao.getValue<String>(_idKey);
    if (id == null) return null;
    return (
      spreadsheetId: id,
      title: await _db.keyValueStoreDao.getValue<String>(_titleKey) ?? '',
      imported: await _db.keyValueStoreDao.getValue<bool>(_importedKey) ?? false,
    );
  }

  /// Linking a sheet starts the change queue from empty: only changes made
  /// from now on are written to it, never the whole history at once.
  Future<void> setConnection({required String spreadsheetId, required String title}) =>
      _db.transaction(() async {
        await _db.delete(_db.sheetChanges).go();
        await _db.keyValueStoreDao.setValue(_idKey, spreadsheetId);
        await _db.keyValueStoreDao.setValue(_titleKey, title);
        await _db.keyValueStoreDao.setValue(_importedKey, false);
      });

  Future<void> markImported() => _db.keyValueStoreDao.setValue(_importedKey, true);

  Future<Set<String>> ignoredRows() async =>
      ((await _db.keyValueStoreDao.getValue<List>(_ignoredRowsKey)) ?? const []).cast<String>().toSet();

  Future<void> ignoreRow(String identity) async =>
      _db.keyValueStoreDao.setValue(_ignoredRowsKey, [...await ignoredRows(), identity]..sort());

  Future<void> clearConnection() => _db.transaction(() async {
        for (final key in [_idKey, _titleKey, _importedKey, _ignoredRowsKey, _lastSyncKey, _lastErrorKey, _skippedKey, _lockKey]) {
          await _db.keyValueStoreDao.deleteKey(key);
        }
        await _db.delete(_db.sheetChanges).go();
        await _db.delete(_db.sheetLinks).go();
        await _db.delete(_db.sheetConflicts).go();
      });

  // ---------------------------------------------------------------------------
  // Status
  // ---------------------------------------------------------------------------

  Future<DateTime?> getLastSyncAt() async {
    final ms = await _db.keyValueStoreDao.getValue<int>(_lastSyncKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<String?> getLastError() => _db.keyValueStoreDao.getValue<String>(_lastErrorKey);

  Future<List<String>> getSkipped() async =>
      ((await _db.keyValueStoreDao.getValue<List>(_skippedKey)) ?? const []).cast<String>();

  Future<void> recordSync({required DateTime at, required List<String> skipped}) async {
    await _db.keyValueStoreDao.setValue(_lastSyncKey, at.millisecondsSinceEpoch);
    await _db.keyValueStoreDao.setValue(_skippedKey, skipped);
    await _db.keyValueStoreDao.deleteKey(_lastErrorKey);
  }

  Future<void> recordError(String message) => _db.keyValueStoreDao.setValue(_lastErrorKey, message);

  Future<bool> tryAcquireLock(DateTime now) async {
    try {
      return await _db.transaction(() async {
        final held = await _db.keyValueStoreDao.getValue<int>(_lockKey);
        if (held != null && now.millisecondsSinceEpoch - held < lockTtl.inMilliseconds) return false;
        await _db.keyValueStoreDao.setValue(_lockKey, now.millisecondsSinceEpoch);
        return true;
      });
    } catch (_) {
      return false;
    }
  }

  Future<void> releaseLock() => _db.keyValueStoreDao.deleteKey(_lockKey);

  // ---------------------------------------------------------------------------
  // Change queue
  // ---------------------------------------------------------------------------

  Future<({List<int> ids, int maxSeq})> readPending() async {
    final rows = await (_db.select(_db.sheetChanges)..orderBy([(c) => OrderingTerm.asc(c.seq)])).get();
    return (
      ids: [for (final r in rows) r.expenseId],
      maxSeq: rows.fold<int>(0, (m, r) => r.seq > m ? r.seq : m),
    );
  }

  Future<void> clearPendingUpTo(int seq) =>
      (_db.delete(_db.sheetChanges)..where((c) => c.seq.isSmallerOrEqualValue(seq))).go();

  Stream<int> watchPendingCount() {
    final count = _db.sheetChanges.seq.count();
    return (_db.selectOnly(_db.sheetChanges)..addColumns([count])).watchSingle().map((r) => r.read(count) ?? 0);
  }

  /// A direct query: a watch stream's first event can be a cached value.
  Future<int> countPending() async {
    final count = _db.sheetChanges.seq.count();
    return (await (_db.selectOnly(_db.sheetChanges)..addColumns([count])).getSingle()).read(count) ?? 0;
  }

  /// Runs [body] (writes that came *from* the sheet) without queueing those
  /// writes to be sent back to the sheet.
  Future<T> fromSheet<T>(Future<T> Function() body) => _db.transaction(() async {
        final max = _db.sheetChanges.seq.max();
        final before = (await (_db.selectOnly(_db.sheetChanges)..addColumns([max])).getSingle()).read(max) ?? 0;
        final result = await body();
        await (_db.delete(_db.sheetChanges)..where((c) => c.seq.isBiggerThanValue(before))).go();
        return result;
      });

  // ---------------------------------------------------------------------------
  // Links
  // ---------------------------------------------------------------------------

  Future<Map<int, SheetLink>> allLinks() async => {
        for (final l in await _db.select(_db.sheetLinks).get())
          l.expenseId: (tab: l.tabTitle, fingerprint: l.fingerprint, confirmed: l.confirmed),
      };

  Future<void> upsertLink(int expenseId, {required String tab, required String fingerprint, bool confirmed = true}) =>
      _db.into(_db.sheetLinks).insertOnConflictUpdate(SheetLinksCompanion.insert(
        expenseId: Value(expenseId),
        tabTitle: tab,
        fingerprint: fingerprint,
        confirmed: Value(confirmed),
      ));

  Future<void> confirmLinks(Iterable<int> expenseIds) =>
      (_db.update(_db.sheetLinks)..where((l) => l.expenseId.isIn(expenseIds)))
          .write(const SheetLinksCompanion(confirmed: Value(true)));

  Future<void> deleteLink(int expenseId) =>
      (_db.delete(_db.sheetLinks)..where((l) => l.expenseId.equals(expenseId))).go();

  // ---------------------------------------------------------------------------
  // Expenses as the sheet sees them
  // ---------------------------------------------------------------------------

  Future<AppExpense?> getExpense(int id) async {
    final e = await _db.expenseDao.getExpenseById(id);
    if (e == null) return null;
    return (
      id: e.id,
      date: e.date,
      description: await _description(e.title, e.categoryId),
      amount: _round(e.baseAmount),
    );
  }

  /// A blank title shows as "Category | Subcategory", as in the app.
  Future<String> _description(String? title, int categoryId) async {
    if (title != null && title.trim().isNotEmpty) return title.trim();
    final categories = {for (final c in await _db.expenseDao.getAllCategories()) c.id: c};
    final category = categories[categoryId];
    if (category == null) return 'Expense';
    final parent = category.parentId == null ? null : categories[category.parentId];
    return parent == null ? category.title : '${parent.title} | ${category.title}';
  }

  static double _round(double v) => (v * 100).roundToDouble() / 100;

  /// Expenses not linked to any sheet row, keyed for matching against
  /// sheet rows: same day, same amount, same description.
  Future<Map<String, List<int>>> unlinkedByFingerprint() async {
    final linked = {for (final l in await _db.select(_db.sheetLinks).get()) l.expenseId};
    final result = <String, List<int>>{};
    for (final e in await _db.select(_db.expenses).get()) {
      if (linked.contains(e.id)) continue;
      final fp = SheetText.fingerprint(e.date, await _description(e.title, e.categoryId), _round(e.baseAmount));
      result.putIfAbsent(fp, () => []).add(e.id);
    }
    return result;
  }

  Future<int> insertFromSheet({
    required DateTime date,
    required String description,
    required double amount,
    required int categoryId,
  }) =>
      _db.expenseDao.addExpense(
        amount: amount,
        baseAmount: amount,
        title: description,
        categoryId: categoryId,
        currency: Currency.inr,
        date: date,
      );

  /// The sheet is in INR, so a changed amount makes the expense an INR one.
  Future<void> updateFromSheet(int id, {required DateTime day, required String description, required double amount}) async {
    final e = await _db.expenseDao.getExpenseById(id);
    if (e == null) return;
    final sameDay = e.date.year == day.year && e.date.month == day.month && e.date.day == day.day;
    final amountChanged = _round(e.baseAmount) != amount;
    await _db.expenseDao.updateExpenseValues(
      id: id,
      amount: amountChanged ? amount : e.amount,
      baseAmount: amountChanged ? amount : e.baseAmount,
      currency: amountChanged ? Currency.inr : e.currency,
      title: description,
      categoryId: e.categoryId,
      date: sameDay ? e.date : DateTime(day.year, day.month, day.day, e.date.hour, e.date.minute),
    );
  }

  Future<void> deleteExpense(int id) => _db.expenseDao.deleteExpense(id);

  // ---------------------------------------------------------------------------
  // Categories
  // ---------------------------------------------------------------------------

  Future<List<({int id, String title, int? parentId})>> categories() async => [
        for (final c in await _db.expenseDao.getAllCategories()) (id: c.id, title: c.title, parentId: c.parentId),
      ];

  Future<int> ensureUncategorized() async {
    for (final c in await _db.expenseDao.getAllCategories()) {
      if (c.title == uncategorizedTitle && c.parentId == null) return c.id;
    }
    return _db.expenseDao.createCategory(title: uncategorizedTitle, icon: 'more_horiz', color: 0xFF9E9E9E);
  }

  Future<Map<String, int>> rules() async => {
        for (final r in await _db.select(_db.categoryRules).get()) r.pattern: r.categoryId,
      };

  Future<void> saveRules(Map<String, int> rules) => _db.batch((b) {
        for (final MapEntry(:key, :value) in rules.entries) {
          b.insert(_db.categoryRules, CategoryRulesCompanion.insert(pattern: key, categoryId: value),
              mode: InsertMode.insertOrReplace);
        }
      });

  // ---------------------------------------------------------------------------
  // Conflicts
  // ---------------------------------------------------------------------------

  Future<void> addConflict(int expenseId, {required String sheetVersion, required String appVersion, required DateTime at}) =>
      _db.into(_db.sheetConflicts).insert(SheetConflictsCompanion.insert(
          expenseId: expenseId, sheetVersion: sheetVersion, appVersion: appVersion, createdAt: at));

  Future<List<SheetConflict>> conflicts() =>
      (_db.select(_db.sheetConflicts)..orderBy([(c) => OrderingTerm.desc(c.createdAt)])).get();

  Future<SheetConflict?> conflict(int id) =>
      (_db.select(_db.sheetConflicts)..where((c) => c.id.equals(id))).getSingleOrNull();

  Future<void> deleteConflict(int id) => (_db.delete(_db.sheetConflicts)..where((c) => c.id.equals(id))).go();

  static String encodeVersion(DateTime date, String description, double amount) =>
      jsonEncode([date.toIso8601String().substring(0, 10), description, amount]);
}
