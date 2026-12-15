import 'dart:convert';
import 'dart:math';

import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/category_cleanup/domain/entities/cleanup_entities.dart';
import 'package:expense_tracker/features/category_cleanup/domain/repositories/category_cleanup_repository.dart';

import '../../domain/entities/sheet_sync_entities.dart';
import '../../domain/repositories/sheet_sync_repository.dart';
import '../datasources/sheet_sync_local_data_source.dart';
import '../datasources/sheets_gateway.dart';
import '../sheet/expenditure_parser.dart';
import '../sheet/expenditure_planner.dart';
import '../sheet/grid_tab.dart';
import '../sheet/sheet_text.dart';

class SheetSyncRepositoryImpl implements SheetSyncRepository, UnreadableRowsRepository {
  SheetSyncRepositoryImpl({
    required SheetSyncLocalDataSource local,
    required SheetsGateway gateway,
    DateTime Function()? clock,
    Random? random,
    Future<bool> Function()? mayWrite,
  })  : _local = local,
        _mayWrite = mayWrite ?? _always,
        _gateway = gateway,
        _now = clock ?? DateTime.now,
        _random = random ?? Random.secure();

  final SheetSyncLocalDataSource _local;
  final SheetsGateway _gateway;
  final DateTime Function() _now;
  final Random _random;

  /// False once another phone has taken over the account.
  final Future<bool> Function() _mayWrite;

  static Future<bool> _always() async => true;

  /// Copied along with the year tabs; see `InterestSheet.title`.
  static const interestTabTitle = 'Credit Interest Payment';

  /// Tag writes per request during the import, well inside API limits.
  static const int tagBatchSize = 500;

  static final RegExp _sheetUrl = RegExp(r'/spreadsheets/d/([a-zA-Z0-9_-]{20,})');
  static final RegExp _bareId = RegExp(r'^[a-zA-Z0-9_-]{20,}$');

  static String? spreadsheetIdFrom(String link) {
    final trimmed = link.trim();
    return _sheetUrl.firstMatch(trimmed)?.group(1) ?? (_bareId.hasMatch(trimmed) ? trimmed : null);
  }

  // ---------------------------------------------------------------------------
  // Connection and status
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<String> connect(String link) async {
    final id = spreadsheetIdFrom(link);
    if (id == null) {
      return Error(const ServerFailure('That is not a Google Sheets link. Copy it from the browser or the Share button.'));
    }
    try {
      final info = await _gateway.getInfo(id);
      final years = info.tabs.where((t) => SheetText.yearOfTab(t.title) != null);
      if (years.isEmpty) {
        return Error(const ServerFailure('No tabs named like "2026 Expenditure" were found in this sheet.'));
      }
      await _local.setConnection(spreadsheetId: id, title: info.title);
      return Success(info.title);
    } on SheetAccessException catch (e) {
      return Error(AuthFailure(e.message));
    } catch (e) {
      return Error(ServerFailure('Could not open the sheet: $e'));
    }
  }

  @override
  ResultVoid adoptSheets({
    required String importSpreadsheetId,
    required String importTitle,
    String? appSpreadsheetId,
    String? appTitle,
  }) =>
      _guard(() async {
        await _local.setConnection(spreadsheetId: importSpreadsheetId, title: importTitle);
        if (appSpreadsheetId == null) return;
        await _local.setAppSheet(spreadsheetId: appSpreadsheetId, title: appTitle ?? '');
        await _local.markAppSheetReady();
        await _local.markImported();
      });

  @override
  ResultVoid disconnect() => _guard(_local.clearConnection);

  @override
  Stream<int> watchPendingChanges() => _local.watchPendingCount();

  @override
  ResultFuture<SheetSyncStatus> getStatus() => _guard(() async {
        final connection = await _local.getConnection();
        return SheetSyncStatus(
          spreadsheetTitle: connection?.importTitle,
          appSheetTitle: connection?.appTitle,
          imported: connection?.imported ?? false,
          lastSyncAt: await _local.getLastSyncAt(),
          lastError: await _local.getLastError(),
          pendingChanges: connection?.appSpreadsheetId == null ? 0 : await _local.countPending(),
          conflicts: (await _local.conflicts()).length,
          skippedRows: await _local.getSkipped(),
        );
      });

  // ---------------------------------------------------------------------------
  // Import
  // ---------------------------------------------------------------------------

  /// Row tags this app owns: ids it has a link for. Any other tag is stale,
  /// left by an earlier install whose data is gone (reinstalled or wiped
  /// without restoring a backup), and its row imports like an untagged one.
  Future<Set<String>> _ownedTags() async => {for (final id in (await _local.allLinks()).keys) '$id'};

  @override
  ResultFuture<ImportPreview> previewImport() => _guard(() async {
        final connection = await _requireConnection();
        final session = await _Session.open(_gateway, connection.importSpreadsheetId);
        await session.readAllYearTabs();

        final categories = await _local.categories();
        final rules = await _local.rules();
        final unlinked = await _local.unlinkedByFingerprint();
        final groups = <String, ({String example, int count, double total})>{};
        final unreadable = <UnreadableRow>[];
        var readable = 0;
        var matched = 0;

        for (final tab in session.yearTabs) {
          // The user's own sheet: any tags in it are from an older version
          // of the app and mean nothing now.
          for (final item in session.parsed(tab.title).items) {
            if (!item.readable) {
              unreadable.add(UnreadableRow(tab: tab.title, row: item.row + 1, text: item.rawText, reason: item.problem!));
              continue;
            }
            readable++;
            if (unlinked.containsKey(item.contentFingerprint)) matched++;
            final key = SheetText.normalize(item.description);
            final g = groups[key];
            groups[key] = (
              example: g?.example ?? item.description,
              count: (g?.count ?? 0) + 1,
              total: (g?.total ?? 0) + item.amount!,
            );
          }
        }

        final sorted = groups.entries.toList()..sort((a, b) => b.value.count.compareTo(a.value.count));
        return ImportPreview(
          tabs: [for (final t in session.yearTabs) t.title],
          readableRows: readable,
          alreadyInApp: matched,
          groups: [
            for (final e in sorted)
              DescriptionGroup(
                key: e.key,
                example: e.value.example,
                count: e.value.count,
                totalAmount: e.value.total,
                suggestedCategoryId: CategorySuggester(categories, rules).suggest(e.key),
              ),
          ],
          unreadable: unreadable,
          categories: [for (final c in categories) (id: c.id, name: CategorySuggester.pathOf(c, categories))],
        );
      });

  /// Reads the user's sheet into expenses. The sheet itself is not touched:
  /// no tags, no links. The app's own sheet ([createAppSheet]) is what gets
  /// synced, once the categories are tidied up.
  @override
  ResultFuture<int> runImport({required Map<String, int> categoryByDescription, int? fallbackCategoryId}) =>
      _locked(() async {
        final connection = await _requireConnection();
        await _local.saveRules(categoryByDescription);
        final session = await _Session.open(_gateway, connection.importSpreadsheetId);
        await session.readAllYearTabs();
        final fallback = fallbackCategoryId ?? await _local.ensureUncategorized();
        final suggester = CategorySuggester(await _local.categories(), await _local.rules());
        // Already in the app (added by hand, or an earlier import): kept,
        // not duplicated.
        final existing = await _local.unlinkedByFingerprint();

        var imported = 0;
        await _local.fromSheet(() async {
          for (final tab in session.yearTabs) {
            for (final item in session.parsed(tab.title).items.where((i) => i.readable)) {
              final matches = existing[item.contentFingerprint];
              if (matches != null && matches.isNotEmpty) {
                matches.removeAt(0);
              } else {
                await _local.insertFromSheet(
                  date: item.date!,
                  description: item.description,
                  amount: item.amount!,
                  categoryId: suggester.suggest(SheetText.normalize(item.description)) ?? fallback,
                );
              }
              imported++;
            }
          }
        });
        await _local.markImported();
        return imported;
      });

  // ---------------------------------------------------------------------------
  // The app's own sheet
  // ---------------------------------------------------------------------------

  /// Copies the user's sheet (year tabs, colour rules, interest tab, with
  /// their formatting) into a new spreadsheet, adds the Category column and
  /// tags each row with its expense. From then on that copy is the synced
  /// sheet; the original is left alone (the app's old tags are removed).
  @override
  ResultFuture<String> createAppSheet() => _locked(() async {
        final connection = await _requireConnection();
        if (!connection.imported) throw StateError("Import the sheet's history first.");
        if (connection.appSpreadsheetId != null) throw StateError('The app sheet already exists.');

        final source = await _gateway.getInfo(connection.importSpreadsheetId);
        final title = '${connection.importTitle} (Expense Tracker)';
        // A set-up that failed half way is finished on the same copy, never a
        // second one; every step below can safely run again.
        var appId = connection.unfinishedAppSpreadsheetId;
        if (appId == null) {
          final copied = source.tabs
              .where((t) =>
                  SheetText.yearOfTab(t.title) != null ||
                  t.title == GoogleSheetsGateway.legendTab ||
                  t.title == interestTabTitle)
              .toList();
          appId = await _gateway.copyToNewSpreadsheet(
            fromSpreadsheetId: connection.importSpreadsheetId,
            tabs: copied,
            title: title,
          );
          await _local.setAppSheet(spreadsheetId: appId, title: title);
        }

        final session = await _Session.open(_gateway, appId);
        await session.readAllYearTabs();
        final planner = ExpenditurePlanner(monthColors: await session.monthColors());
        final years = session.yearTabs.toList();
        if (years.isNotEmpty) {
          // A copy may carry the original's old tags: start clean.
          await session.apply([UntagAll(years.first.sheetId)]);
        }

        // Rows fixed in clean-up: their expenses are written in properly below.
        for (final identity in await _local.fixedRows()) {
          final row = _rowByIdentity(session, identity);
          if (row != null) await session.apply(planner.delete(row.parsed, row.item));
        }

        // Each row that is an expense gets its tag and its Category cell.
        final unlinked = await _local.unlinkedByFingerprint();
        final links = <({int id, String tab, String fingerprint})>[];
        for (final tab in years) {
          final edits = <SheetEdit>[SetValues(tab.sheetId, 0, ExpenditureParser.colCategory, [['Category']])];
          for (final item in session.parsed(tab.title).items.where((i) => i.readable)) {
            final matches = unlinked[item.contentFingerprint];
            if (matches == null || matches.isEmpty) continue;
            final id = matches.removeAt(0);
            final app = (await _local.getExpense(id))!;
            edits
              ..add(TagRow(tab.sheetId, item.row, '$id'))
              ..add(SetValues(tab.sheetId, item.row, ExpenditureParser.colCategory, [[app.category]]));
            links.add((
              id: id,
              tab: tab.title,
              fingerprint: SheetText.fingerprint(item.date!, item.description, item.amount!, category: app.category),
            ));
          }
          for (var i = 0; i < edits.length; i += tagBatchSize) {
            await session.apply(edits.sublist(i, min(i + tagBatchSize, edits.length)));
          }
        }

        await _local.fromSheet(() async {
          for (final l in links) {
            await _local.upsertLink(l.id, tab: l.tab, fingerprint: l.fingerprint);
          }
        });
        await _local.clearFixedRows();
        // Expenses the copy does not have (added in the app since the
        // import, or fixed in clean-up) are written in by the first sync.
        await _local.queue([for (final ids in unlinked.values) ...ids]);

        // The original is the user's again: remove the old app tags.
        try {
          final first = source.tabs.where((t) => SheetText.yearOfTab(t.title) != null).firstOrNull;
          if (first != null) await _gateway.apply(connection.importSpreadsheetId, [UntagAll(first.sheetId)]);
        } catch (_) {
          // Harmless leftovers; nothing reads them any more.
        }

        await _local.markAppSheetReady();
        await _sync(appId, fullScan: true);
        return title;
      });

  static ({ParsedTab parsed, ParsedItem item})? _rowByIdentity(_Session session, String identity) {
    final tab = identity.split('|').first;
    if (!session.readTitles.contains(tab)) return null;
    final parsed = session.parsed(tab);
    final hit = _unreadableIn(parsed).where((r) => r.row.identity == identity).firstOrNull;
    if (hit == null) return null;
    return (parsed: parsed, item: parsed.items.firstWhere((i) => i.row == hit.row.gridRow));
  }

  // ---------------------------------------------------------------------------
  // Sync
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<SyncReport> sync({bool fullScan = false}) async {
    final result = await _locked(() async {
      final connection = await _local.getConnection();
      final appId = connection?.appSpreadsheetId;
      // Only the app's own sheet is synced, once it exists.
      if (connection == null || !connection.imported || appId == null) return SyncReport()..ran = false;
      return _sync(appId, fullScan: fullScan);
    });
    if (result case Error(:final failure)) await _local.recordError(failure.message);
    return result;
  }

  Future<SyncReport> _sync(String spreadsheetId, {required bool fullScan}) async {
    final report = SyncReport();
    final now = _now();
    final session = await _Session.open(_gateway, spreadsheetId);
    final pending = await _local.readPending();
    var links = await _local.allLinks();

    // Which tabs to read: all of them on a full scan; otherwise this year
    // (and last year in January, for late entries), plus every tab a
    // pending change touches.
    final wanted = <String>{SheetText.yearTabTitle(now.year)};
    if (now.month == 1) wanted.add(SheetText.yearTabTitle(now.year - 1));
    for (final id in pending.ids) {
      if (links[id] case final link?) wanted.add(link.tab);
      if (await _local.getExpense(id) case final e?) wanted.add(SheetText.yearTabTitle(e.date.year));
    }
    for (final tab in session.yearTabs) {
      if (fullScan || wanted.contains(tab.title)) await session.read(tab);
    }
    final pendingIds = pending.ids.toSet();

    // ---- Sheet -> app --------------------------------------------------------
    final tagged = <String, ({String tab, ParsedItem item})>{};
    for (final title in session.readTitles) {
      for (final item in session.parsed(title).items) {
        if (item.tag != null) tagged.putIfAbsent(item.tag!, () => (tab: title, item: item));
      }
    }

    // A tag missing from its tab may have moved with its row to a tab this
    // sync did not read; ask Sheets before treating it as deleted.
    final movedTo = <int, String>{};
    for (final MapEntry(key: id, value: link) in links.entries) {
      if (link.confirmed && session.readTitles.contains(link.tab) && !tagged.containsKey('$id')) {
        final sheetId = await _gateway.findTaggedSheetId(spreadsheetId, '$id');
        final other = session.titleOf(sheetId);
        if (other != null && other != link.tab) movedTo[id] = other;
      }
    }

    final tagEdits = <String, List<SheetEdit>>{};
    void tagEdit(String tab, SheetEdit edit) => tagEdits.putIfAbsent(tab, () => []).add(edit);
    final newlyTagged = <int>[];

    await _local.fromSheet(() async {
      final suggester = CategorySuggester(await _local.categories(), await _local.rules());
      int? fallback;

      for (final MapEntry(key: id, value: link) in links.entries) {
        if (!session.readTitles.contains(link.tab)) continue;
        final hit = tagged['$id'];
        final isPending = pendingIds.contains(id);

        if (!link.confirmed) {
          await _reconcileUnconfirmed(session, id, link, hit, tagEdit, newlyTagged);
          continue;
        }
        if (movedTo[id] case final tab?) {
          await _local.upsertLink(id, tab: tab, fingerprint: link.fingerprint);
          continue;
        }
        if (hit == null || hit.item.isEmpty) {
          // Deleted (or emptied) in the sheet.
          if (hit != null) tagEdit(hit.tab, UntagExpense(session.sheetIdOf(hit.tab), '$id'));
          await _local.deleteLink(id);
          final app = await _local.getExpense(id);
          if (isPending && app != null) {
            // Also changed in the app: the app's version wins and is
            // written back as a new row below.
            await _conflict(id, sheet: null, app: app, now: now);
            report.conflicts++;
          } else if (app != null) {
            await _local.deleteExpense(id);
            report.deletedFromSheet++;
          }
          continue;
        }
        if (!hit.item.readable) {
          report.skipped.add(UnreadableRow(tab: hit.tab, row: hit.item.row + 1, text: hit.item.rawText, reason: hit.item.problem!).toString());
          continue;
        }
        final sheetFp = hit.item.fingerprint!;
        if (sheetFp == link.fingerprint) continue;
        if (isPending) {
          // Both sides changed. The sheet keeps no edit times, so the app's
          // version wins; the sheet's is kept in the conflict list.
          final app = await _local.getExpense(id);
          await _conflict(id, sheet: hit.item, app: app, now: now);
          report.conflicts++;
          continue;
        }
        // A category typed in column F re-files the expense (an empty cell
        // keeps it where it is).
        await _local.updateFromSheet(id,
            day: hit.item.date!,
            description: hit.item.description,
            amount: hit.item.amount!,
            categoryId: await _local.categoryForPath(hit.item.category));
        await _local.upsertLink(id, tab: hit.tab, fingerprint: sheetFp);
        report.updatedFromSheet++;
      }

      // Rows the app does not know yet: typed into the sheet by hand, or
      // tagged with an id the app no longer has.
      final ignored = await _local.ignoredRows();
      for (final title in session.readTitles) {
        for (final item in session.parsed(title).items) {
          final tagId = item.tag == null ? null : int.tryParse(item.tag!);
          if (tagId != null && links.containsKey(tagId)) continue;
          if (tagId != null && await _local.getExpense(tagId) != null) {
            // Tagged but the link was lost (e.g. the app stopped right after
            // writing the row): adopt it.
            if (item.readable) await _local.upsertLink(tagId, tab: title, fingerprint: item.fingerprint!);
            continue;
          }
          if (!item.readable) {
            if (item.tag == null && !item.isEmpty && !ignored.contains(_identity(session.parsed(title), item))) {
              report.skipped.add(UnreadableRow(tab: title, row: item.row + 1, text: item.rawText, reason: item.problem!).toString());
            }
            continue;
          }
          if (session.claimed(title, item.row)) continue;
          final category = await _local.categoryForPath(item.category) ??
              suggester.suggest(SheetText.normalize(item.description)) ??
              (fallback ??= await _local.ensureUncategorized());
          final id = await _local.insertFromSheet(
              date: item.date!, description: item.description, amount: item.amount!, categoryId: category);
          await _local.upsertLink(id, tab: title, fingerprint: item.fingerprint!, confirmed: false);
          final sheetId = session.sheetIdOf(title);
          if (item.tag != null) tagEdit(title, UntagExpense(sheetId, item.tag!));
          tagEdit(title, TagRow(sheetId, item.row, '$id'));
          newlyTagged.add(id);
          report.addedFromSheet++;
        }
      }
    });

    for (final edits in tagEdits.values) {
      await session.apply(edits); // One batch per tab.
    }
    await _local.confirmLinks(newlyTagged);

    // ---- App -> sheet --------------------------------------------------------
    links = await _local.allLinks();
    final planner = ExpenditurePlanner(monthColors: await session.monthColors());
    for (final id in pending.ids) {
      final app = await _local.getExpense(id);
      final link = links[id];
      final current = link == null ? null : await _findTagged(session, link.tab, id);

      if (app == null) {
        if (current != null) {
          await session.apply(planner.delete(current.parsed, current.item));
          report.deletedInSheet++;
        }
        await _local.deleteLink(id);
        continue;
      }

      final entry = SheetEntry(
        expenseId: '$id',
        date: app.date,
        description: app.description,
        amount: app.amount,
        category: app.category,
      );
      final target = SheetText.yearTabTitle(app.date.year);
      if (current != null && current.item.fingerprint == entry.fingerprint) {
        await _local.upsertLink(id, tab: current.title, fingerprint: entry.fingerprint);
        continue;
      }
      if (current != null && current.title == target && current.item.date == DateTime(app.date.year, app.date.month, app.date.day)) {
        await session.apply(planner.updateInPlace(current.parsed, current.item, entry));
      } else {
        if (current != null) await session.apply(planner.delete(current.parsed, current.item));
        await session.ensureYearTab(app.date.year, planner, _newSheetId);
        await session.apply(planner.insert(session.parsed(target), entry));
      }
      await _local.upsertLink(id, tab: target, fingerprint: entry.fingerprint);
      report.writtenToSheet++;
    }
    await _local.clearPendingUpTo(pending.maxSeq);
    await _local.recordSync(at: now, skipped: report.skipped);
    return report;
  }

  /// An imported row whose tag write may not have landed: tag it now if the
  /// row is still there (found by its content), else forget the link.
  Future<void> _reconcileUnconfirmed(
    _Session session,
    int id,
    SheetLink link,
    ({String tab, ParsedItem item})? hit,
    void Function(String, SheetEdit) tagEdit,
    List<int> confirmed,
  ) async {
    if (hit != null) {
      confirmed.add(id);
      return;
    }
    final row = session.parsed(link.tab).items.where((i) => i.tag == null && i.fingerprint == link.fingerprint);
    final free = row.where((i) => !session.claimed(link.tab, i.row)).firstOrNull;
    if (free == null) {
      await _local.deleteLink(id);
      return;
    }
    session.claim(link.tab, free.row);
    tagEdit(link.tab, TagRow(session.sheetIdOf(link.tab), free.row, '$id'));
    confirmed.add(id);
  }

  Future<({String title, ParsedTab parsed, ParsedItem item})?> _findTagged(_Session session, String title, int id) async {
    final tab = session.info.tab(title);
    if (tab == null) return null;
    if (!session.readTitles.contains(title)) await session.read(tab);
    final parsed = session.parsed(title);
    final item = parsed.itemTagged('$id');
    return item == null ? null : (title: title, parsed: parsed, item: item);
  }

  Future<void> _conflict(int id, {required ParsedItem? sheet, required AppExpense? app, required DateTime now}) =>
      _local.addConflict(
        id,
        sheetVersion: sheet == null ? '' : SheetSyncLocalDataSource.encodeVersion(sheet.date!, sheet.description, sheet.amount!),
        appVersion: app == null ? '' : SheetSyncLocalDataSource.encodeVersion(app.date, app.description, app.amount),
        at: now,
      );

  int _newSheetId() => 1000000 + _random.nextInt(1 << 30);

  // ---------------------------------------------------------------------------
  // Conflicts
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<List<SheetConflictEntry>> conflicts() => _guard(() async => [
        for (final c in await _local.conflicts())
          SheetConflictEntry(
            id: c.id,
            expenseId: c.expenseId,
            sheetVersion: _describe(c.sheetVersion),
            appVersion: _describe(c.appVersion),
            at: c.createdAt,
          ),
      ]);

  static String? _describe(String encoded) {
    if (encoded.isEmpty) return null;
    final v = jsonDecode(encoded) as List;
    return '${v[0]} · ${v[1]} · ₹${(v[2] as num).toStringAsFixed(0)}';
  }

  @override
  ResultVoid useSheetVersion(int conflictId) => _guard(() async {
        final c = await _local.conflict(conflictId);
        if (c == null) return;
        if (c.sheetVersion.isEmpty) {
          await _local.deleteExpense(c.expenseId);
        } else {
          final v = jsonDecode(c.sheetVersion) as List;
          await _local.updateFromSheet(c.expenseId,
              day: DateTime.parse(v[0] as String), description: v[1] as String, amount: (v[2] as num).toDouble());
        }
        await _local.deleteConflict(conflictId);
      });

  @override
  ResultVoid dismissConflict(int conflictId) => _guard(() => _local.deleteConflict(conflictId));

  // ---------------------------------------------------------------------------
  // Unreadable rows
  // ---------------------------------------------------------------------------

  @override
  ResultFuture<List<UnreadableSheetRow>> rows() => _guard(() async {
        final connection = await _requireConnection();
        // The app's sheet once it exists (a copy, so the same rows); until
        // then the user's own, only read.
        final appId = connection.appSpreadsheetId;
        final session = await _Session.open(_gateway, appId ?? connection.importSpreadsheetId);
        await session.readAllYearTabs();
        final owned = appId == null ? const <String>{} : await _ownedTags();
        final done = {...await _local.ignoredRows(), ...await _local.fixedRows()};
        return [
          for (final tab in session.yearTabs)
            for (final row in _unreadableIn(session.parsed(tab.title)))
              if (!owned.contains(row.tag) && !done.contains(row.row.identity)) row.row,
        ];
      });

  @override
  ResultVoid fix(UnreadableSheetRow row, RowFix fix) => _locked(() async {
        final categoryId = fix.categoryId;
        final description = fix.description.trim();
        if (categoryId == null) throw StateError('Pick a category first.');
        if (description.isEmpty || fix.amount <= 0) throw StateError('It needs a description and an amount.');

        final connection = await _requireConnection();
        final appId = connection.appSpreadsheetId;
        if (appId == null) {
          // The user's own sheet is never written to: the expense is added
          // now, and the row is replaced in the copy when the app sheet is
          // made.
          await _local.fromSheet(() => _local.insertFromSheet(
                date: fix.date,
                description: description,
                amount: fix.amount,
                categoryId: categoryId,
              ));
          await _local.markRowFixed(row.identity);
          return;
        }
        final session = await _Session.open(_gateway, appId);
        final tab = session.info.tab(row.tab);
        if (tab == null) throw StateError('The tab "${row.tab}" is gone.');
        await session.read(tab);
        if (_find(session, row) == null) throw StateError('That row changed in the sheet. Reload and try again.');

        // The corrected row goes in first and the old one comes out after,
        // so a failure in between leaves a duplicate to notice, never a gap.
        final planner = ExpenditurePlanner(monthColors: await session.monthColors());
        final id = await _local.fromSheet(() => _local.insertFromSheet(
              date: fix.date,
              description: description,
              amount: fix.amount,
              categoryId: categoryId,
            ));
        final entry = SheetEntry(
          expenseId: '$id',
          date: fix.date,
          description: description,
          amount: fix.amount,
          category: await _local.categoryPathOf(categoryId),
        );
        final target = SheetText.yearTabTitle(fix.date.year);
        try {
          await session.ensureYearTab(fix.date.year, planner, _newSheetId);
          await session.apply(planner.insert(session.parsed(target), entry));
        } catch (_) {
          await _local.fromSheet(() => _local.deleteExpense(id));
          rethrow;
        }
        await _local.upsertLink(id, tab: target, fingerprint: entry.fingerprint);

        // Found again by content: the insert may have moved it down a row.
        final old = _find(session, row);
        if (old != null) await session.apply(planner.delete(old.parsed, old.item));
      });

  @override
  ResultVoid ignore(UnreadableSheetRow row) => _guard(() => _local.ignoreRow(row.identity));

  static Iterable<({UnreadableSheetRow row, String? tag})> _unreadableIn(ParsedTab parsed) sync* {
    for (final month in parsed.months) {
      for (final day in month.days) {
        for (final item in day.items) {
          if (item.readable || item.isEmpty) continue;
          yield (
            row: UnreadableSheetRow(
              tab: parsed.grid.title,
              gridRow: item.row,
              year: parsed.year,
              monthLabel: month.label,
              month: month.month,
              dayLabel: day.label,
              rawText: item.rawText,
              description: item.description,
              amount: item.amount,
              problem: item.problem!,
              isTotalLine: item.isTotalLine,
            ),
            tag: item.tag,
          );
        }
      }
    }
  }

  static String _identity(ParsedTab parsed, ParsedItem item) => [
        for (final r in _unreadableIn(parsed))
          if (r.row.gridRow == item.row) r.row.identity,
      ].firstOrNull ?? '';

  /// [row] in the sheet as it is now: same tab, month, day and text, the
  /// nearest one to where it was if the text repeats.
  static ({ParsedTab parsed, ParsedItem item})? _find(_Session session, UnreadableSheetRow row) {
    final parsed = session.parsed(row.tab);
    final matches = _unreadableIn(parsed).where((r) => r.row.identity == row.identity).toList()
      ..sort((a, b) => (a.row.gridRow - row.gridRow).abs().compareTo((b.row.gridRow - row.gridRow).abs()));
    if (matches.isEmpty) return null;
    final item = parsed.items.firstWhere((i) => i.row == matches.first.row.gridRow);
    return (parsed: parsed, item: item);
  }

  // ---------------------------------------------------------------------------

  Future<SheetConnection> _requireConnection() async {
    final connection = await _local.getConnection();
    if (connection == null) throw StateError('No Google Sheet is linked.');
    return connection;
  }

  ResultFuture<T> _locked<T>(Future<T> Function() body) async {
    if (!await _mayWrite()) {
      return Error(const AuthFailure('You signed in on another phone, so this one no longer syncs.'));
    }
    if (!await _local.tryAcquireLock(_now())) {
      return Error(const ServerFailure('A sheet sync is already running.'));
    }
    try {
      return await _guard(body);
    } finally {
      await _local.releaseLock();
    }
  }

  ResultFuture<T> _guard<T>(Future<T> Function() body) async {
    try {
      return Success(await body());
    } on SheetAccessException catch (e) {
      return Error(AuthFailure(e.message));
    } on StateError catch (e) {
      return Error(ServerFailure(e.message));
    } catch (e) {
      return Error(ServerFailure('$e'));
    }
  }
}

/// The spreadsheet as this sync run sees it: tabs read so far, kept up to
/// date locally as edits are sent, so a tab is downloaded at most once.
class _Session {
  _Session(this._gateway, this.spreadsheetId, this.info);

  static Future<_Session> open(SheetsGateway gateway, String spreadsheetId) async =>
      _Session(gateway, spreadsheetId, await gateway.getInfo(spreadsheetId));

  final SheetsGateway _gateway;
  final String spreadsheetId;
  SpreadsheetInfo info;
  final GridWorkbook book = GridWorkbook(const []);
  final Map<String, ParsedTab> _parsed = {};
  final Set<String> _claimed = {};
  Map<int, String>? _colors;

  Iterable<SheetTabInfo> get yearTabs =>
      info.tabs.where((t) => SheetText.yearOfTab(t.title) != null).toList()
        ..sort((a, b) => SheetText.yearOfTab(a.title)!.compareTo(SheetText.yearOfTab(b.title)!));

  Set<String> get readTitles => {for (final t in book.tabs.values) t.title};

  Future<void> read(SheetTabInfo tab) async {
    book.tabs[tab.sheetId] = await _gateway.readTab(spreadsheetId, tab);
    _parsed.remove(tab.title);
  }

  Future<void> readAllYearTabs() async {
    for (final tab in yearTabs) {
      await read(tab);
    }
  }

  ParsedTab parsed(String title) =>
      _parsed[title] ??= const ExpenditureParser().parse(book.byTitle(title)!);

  int sheetIdOf(String title) => info.tab(title)!.sheetId;

  String? titleOf(int? sheetId) => info.tabs.where((t) => t.sheetId == sheetId).firstOrNull?.title;

  /// Marks a row as spoken for within this run, so two links never take it.
  void claim(String title, int row) => _claimed.add('$title#$row');

  bool claimed(String title, int row) => _claimed.contains('$title#$row');

  Future<Map<int, String>> monthColors() async => _colors ??= await _gateway.readMonthColors(spreadsheetId);

  Future<void> apply(List<SheetEdit> edits) async {
    if (edits.isEmpty) return;
    await _gateway.apply(spreadsheetId, edits);
    book.apply(edits);
    _parsed.clear();
  }

  /// Creates "YYYY Expenditure" from the latest existing year tab if needed.
  Future<void> ensureYearTab(int year, ExpenditurePlanner planner, int Function() newSheetId) async {
    final title = SheetText.yearTabTitle(year);
    if (info.tab(title) case final tab?) {
      if (!readTitles.contains(title)) await read(tab);
      return;
    }
    final template = yearTabs.last;
    if (!readTitles.contains(template.title)) await read(template);
    final id = newSheetId();
    await apply(planner.createYearTab(
      template: book.tabs[template.sheetId]!,
      templateRowCount: template.rowCount,
      year: year,
      newSheetId: id,
    ));
    info = await _gateway.getInfo(spreadsheetId);
    _parsed.clear();
  }
}

/// Suggests a category for a sheet description: a saved rule first, then a
/// category with the same name, then common words ("lunch" -> food).
class CategorySuggester {
  CategorySuggester(this._categories, this._rules);

  final List<({int id, String title, int? parentId})> _categories;
  final Map<String, int> _rules;

  static const Map<String, List<String>> _keywords = {
    'food': ['lunch', 'dinner', 'breakfast', 'snack', 'food', 'iftar', 'chocolate', 'sweet', 'tea', 'coffee', 'juice', 'fruit', 'biryani', 'curry', 'restaurant'],
    'travel': ['travel', 'cab', 'auto', 'bus', 'train', 'metro', 'flight', 'petrol', 'fuel', 'uber', 'ola', 'rapido'],
    'bills': ['recharge', 'electricity', 'internet', 'wifi', 'rent', 'bill'],
    'shopping': ['clothes', 'shoes', 'shopping', 'daily use', 'home things', 'amazon', 'flipkart'],
  };

  static String pathOf(({int id, String title, int? parentId}) c, List<({int id, String title, int? parentId})> all) {
    final parent = all.where((p) => p.id == c.parentId).firstOrNull;
    return parent == null ? c.title : '${parent.title} | ${c.title}';
  }

  int? suggest(String normalized) {
    final ruled = _rules[normalized];
    if (ruled != null && _categories.any((c) => c.id == ruled)) return ruled;

    for (final c in _categories) {
      if (SheetText.normalize(c.title) == normalized) return c.id;
    }
    for (final MapEntry(key: group, value: words) in _keywords.entries) {
      // Whole-word starts only: "snack" matches "snacks", "rent" does not
      // match "current".
      if (words.any((w) => RegExp('\\b${RegExp.escape(w)}').hasMatch(normalized))) {
        final match = _categories.where((c) => c.parentId == null && SheetText.normalize(c.title).contains(group)).firstOrNull;
        if (match != null) return match.id;
      }
    }
    return null;
  }
}
