import 'package:expense_tracker/core/error/result.dart';

import '../entities/sheet_sync_entities.dart';

/// Two-way sync between the app and the user's own Google Sheet.
abstract interface class SheetSyncRepository {
  /// Links the sheet behind [link] (a Sheets URL or a bare spreadsheet id)
  /// after checking it has "YYYY Expenditure" tabs. Returns its title.
  ResultFuture<String> connect(String link);

  ResultVoid disconnect();

  ResultFuture<SheetSyncStatus> getStatus();

  Stream<int> watchPendingChanges();

  /// Reads every year tab to show what an import would do.
  ResultFuture<ImportPreview> previewImport();

  /// Imports the sheet's history, filing each description under
  /// [categoryByDescription] (keys from [DescriptionGroup.key]) and anything
  /// unmapped under [fallbackCategoryId], or "Uncategorized" if `null`.
  ResultFuture<int> runImport({required Map<String, int> categoryByDescription, int? fallbackCategoryId});

  /// Sends app changes to the sheet and brings sheet edits into the app.
  /// [fullScan] reads every year tab; otherwise only the current year's
  /// (and last year's in January), plus tabs with pending changes.
  ResultFuture<SyncReport> sync({bool fullScan = false});

  ResultFuture<List<SheetConflictEntry>> conflicts();

  /// Applies the sheet's version of a conflict to the app (it is then
  /// written back to the sheet on the next sync, which is a no-op there).
  ResultVoid useSheetVersion(int conflictId);

  ResultVoid dismissConflict(int conflictId);
}
