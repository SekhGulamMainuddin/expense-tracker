import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:expense_tracker/core/database/app_database.dart';
import 'package:expense_tracker/core/domain/entities/currency.dart';

import '../sheet/sheet_text.dart';

typedef SheetLink = ({String tab, String fingerprint, bool confirmed});

/// The user's own sheet (read once, at import) and the sheet the app made
/// and keeps in sync ([appSpreadsheetId], null until it is created).
typedef SheetConnection = ({
  String importSpreadsheetId,
  String importTitle,
  bool imported,
  String? appSpreadsheetId,
  String? appTitle,
  String? unfinishedAppSpreadsheetId,
});

/// An app expense as the sheet shows it.
typedef AppExpense = ({int id, DateTime date, String description, double amount, String category});

/// All database access of the sheet sync.
class SheetSyncLocalDataSource {
  SheetSyncLocalDataSource(this._db);

  final AppDatabase _db;

  // Linked-sheet settings travel with the Drive backup...
  /// The app's own sheet. Its presence is what makes the triggers queue
  /// changes, so nothing is queued before that sheet exists.
  static const _idKey = AppDatabase.sheetIdKey;
  static const _titleKey = 'sheet.title';
  static const _importIdKey = 'sheet.importSpreadsheetId';
  static const _importTitleKey = 'sheet.importTitle';
  static const _importedKey = 'sheet.imported';

  /// Set once the app sheet is fully set up (copied, tagged); until then
  /// its id is kept only so a retry finishes the same copy.
  static const _appReadyKey = 'sheet.appReady';

  /// Unreadable rows fixed before the app sheet existed; removed from the
  /// copy when it is made (their expenses are written in properly).
  static const _fixedRowsKey = 'sheet.fixedRows';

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
    await _migrateSingleSheetSetup();
    final importId = await _db.keyValueStoreDao.getValue<String>(_importIdKey);
    if (importId == null) return null;
    final appId = await _db.keyValueStoreDao.getValue<String>(_idKey);
    final ready = appId != null && (await _db.keyValueStoreDao.getValue<bool>(_appReadyKey) ?? false);
    return (
      importSpreadsheetId: importId,
      importTitle: await _db.keyValueStoreDao.getValue<String>(_importTitleKey) ?? '',
      imported: await _db.keyValueStoreDao.getValue<bool>(_importedKey) ?? false,
      appSpreadsheetId: ready ? appId : null,
      appTitle: ready ? await _db.keyValueStoreDao.getValue<String>(_titleKey) : null,
      unfinishedAppSpreadsheetId: ready ? null : appId,
    );
  }

  /// Before the app made its own sheet, the linked sheet was synced (and
  /// tagged) directly. That sheet becomes the read-only import sheet; the
  /// sync pauses (links and queue cleared) until the app sheet is created.
  /// Also runs on data restored from such a backup.
  Future<void> _migrateSingleSheetSetup() async {
    if (await _db.keyValueStoreDao.getValue<String>(_importIdKey) != null) return;
    final legacyId = await _db.keyValueStoreDao.getValue<String>(_idKey);
    if (legacyId == null) return;
    await _db.transaction(() async {
      await _db.keyValueStoreDao.setValue(_importIdKey, legacyId);
      await _db.keyValueStoreDao.setValue(_importTitleKey, await _db.keyValueStoreDao.getValue<String>(_titleKey) ?? '');
      await _db.keyValueStoreDao.deleteKey(_idKey);
      await _db.keyValueStoreDao.deleteKey(_titleKey);
      await _db.delete(_db.sheetLinks).go();
      await _db.delete(_db.sheetChanges).go();
    });
  }

  /// Links the user's own sheet, to import from.
  Future<void> setConnection({required String spreadsheetId, required String title}) =>
      _db.transaction(() async {
        await _db.delete(_db.sheetChanges).go();
        await _db.keyValueStoreDao.setValue(_importIdKey, spreadsheetId);
        await _db.keyValueStoreDao.setValue(_importTitleKey, title);
        await _db.keyValueStoreDao.setValue(_importedKey, false);
      });

  /// The app sheet's copy exists (set-up may still be running). Changes
  /// made from now on are queued for it.
  Future<void> setAppSheet({required String spreadsheetId, required String title}) async {
    await _db.keyValueStoreDao.setValue(_titleKey, title);
    await _db.keyValueStoreDao.setValue(_idKey, spreadsheetId);
  }

  /// Set-up finished: from now on the app sheet is the synced sheet.
  Future<void> markAppSheetReady() => _db.keyValueStoreDao.setValue(_appReadyKey, true);

  Future<Set<String>> fixedRows() async =>
      ((await _db.keyValueStoreDao.getValue<List>(_fixedRowsKey)) ?? const []).cast<String>().toSet();

  Future<void> markRowFixed(String identity) async =>
      _db.keyValueStoreDao.setValue(_fixedRowsKey, [...await fixedRows(), identity]..sort());

  Future<void> clearFixedRows() => _db.keyValueStoreDao.deleteKey(_fixedRowsKey);

  /// Queues [ids] to be written to the sheet by the next sync.
  Future<void> queue(Iterable<int> ids) => _db.batch((b) {
        for (final id in ids) {
          b.insert(_db.sheetChanges, SheetChangesCompanion.insert(expenseId: id), mode: InsertMode.insertOrIgnore);
        }
      });

  Future<void> markImported() => _db.keyValueStoreDao.setValue(_importedKey, true);

  Future<Set<String>> ignoredRows() async =>
      ((await _db.keyValueStoreDao.getValue<List>(_ignoredRowsKey)) ?? const []).cast<String>().toSet();

  Future<void> ignoreRow(String identity) async =>
      _db.keyValueStoreDao.setValue(_ignoredRowsKey, [...await ignoredRows(), identity]..sort());

  Future<void> clearConnection() => _db.transaction(() async {
        for (final key in [_idKey, _titleKey, _appReadyKey, _importIdKey, _importTitleKey, _importedKey, _ignoredRowsKey, _fixedRowsKey, _lastSyncKey, _lastErrorKey, _skippedKey, _lockKey]) {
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
      category: await categoryPathOf(e.categoryId),
    );
  }

  /// "Food & Drinks › Snacks", as the app sheet's Category column shows it.
  Future<String> categoryPathOf(int categoryId) async {
    final categories = {for (final c in await _db.expenseDao.getAllCategories()) c.id: c};
    final category = categories[categoryId];
    if (category == null) return '';
    final parent = category.parentId == null ? null : categories[category.parentId];
    return SheetText.categoryPath(category.title, parent?.title);
  }

  /// The category a typed path names, created if it does not exist yet
  /// (the user typed it in the sheet, so they want it). Null for an empty
  /// path.
  Future<int?> categoryForPath(String? path) async {
    final parsed = SheetText.parseCategoryPath(path);
    if (parsed == null) return null;
    final all = await _db.expenseDao.getAllCategories();
    bool same(String a, String b) => SheetText.normalize(a) == SheetText.normalize(b);
    final parent = all.where((c) => c.parentId == null && same(c.title, parsed.parent)).firstOrNull;
    final parentId = parent?.id ??
        await _db.expenseDao.createCategory(title: parsed.parent, icon: 'category', color: 0xFF9E9E9E);
    final childTitle = parsed.child;
    if (childTitle == null) return parentId;
    final child = all.where((c) => c.parentId == parentId && same(c.title, childTitle)).firstOrNull;
    return child?.id ??
        await _db.expenseDao.createCategory(title: childTitle, icon: 'category', color: 0xFF9E9E9E, parentId: parentId);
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
  Future<void> updateFromSheet(int id,
      {required DateTime day, required String description, required double amount, int? categoryId}) async {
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
      categoryId: categoryId ?? e.categoryId,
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
