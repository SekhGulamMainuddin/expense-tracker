import 'package:dio/dio.dart';

import '../sheet/grid_tab.dart';
import '../sheet/sheet_text.dart';

class SheetTabInfo {
  const SheetTabInfo({required this.sheetId, required this.title, required this.index, required this.rowCount});

  final int sheetId;
  final String title;
  final int index;

  /// Size of the tab's grid, which can exceed the rows holding data.
  final int rowCount;
}

class SpreadsheetInfo {
  const SpreadsheetInfo({required this.title, required this.tabs});

  final String title;
  final List<SheetTabInfo> tabs;

  SheetTabInfo? tab(String title) => tabs.where((t) => t.title == title).firstOrNull;
}

/// The sheet could not be opened: wrong link, no access, or the Sheets
/// permission was not granted.
class SheetAccessException implements Exception {
  SheetAccessException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Everything the sync needs from Google Sheets.
abstract interface class SheetsGateway {
  Future<SpreadsheetInfo> getInfo(String spreadsheetId);

  /// Columns A–F of [tab] with merges and row tags.
  Future<GridTab> readTab(String spreadsheetId, SheetTabInfo tab);

  /// Month -> `#RRGGBB` from the "Color Code Rules" tab; empty if absent.
  Future<Map<int, String>> readMonthColors(String spreadsheetId);

  /// Sends [edits] as one atomic batch.
  Future<void> apply(String spreadsheetId, List<SheetEdit> edits);

  /// The tab holding [expenseId]'s tag anywhere in the spreadsheet.
  Future<int?> findTaggedSheetId(String spreadsheetId, String expenseId);

  /// A new spreadsheet named [title] holding copies of [tabs] of
  /// [fromSpreadsheetId] (values and formatting, same names, same order).
  /// The source is only read. Returns the new spreadsheet's id.
  Future<String> copyToNewSpreadsheet({
    required String fromSpreadsheetId,
    required List<SheetTabInfo> tabs,
    required String title,
  });
}

class GoogleSheetsGateway implements SheetsGateway {
  GoogleSheetsGateway(this._dio);

  final Dio _dio;

  static const baseUrl = 'https://sheets.googleapis.com/v4/spreadsheets';
  static const legendTab = 'Color Code Rules';

  /// Dio that attaches a token for the Sheets scope to every request.
  static Dio createDio(Future<String?> Function() accessToken) {
    final dio = Dio(BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ));
    dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        final token = await accessToken();
        if (token != null) options.headers['Authorization'] = 'Bearer $token';
        handler.next(options);
      },
    ));
    return dio;
  }

  static String _a1(String title, String range) => "'${title.replaceAll("'", "''")}'!$range";

  Future<Map<String, dynamic>> _get(String path, Map<String, dynamic> query) => _guard(() async {
        final response = await _dio.get<Map<String, dynamic>>(path, queryParameters: query);
        return response.data ?? const {};
      });

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        throw SheetAccessException(
            'No access to this sheet. Grant the Google Sheets permission and make sure this account can edit the sheet.');
      }
      if (status == 404) throw SheetAccessException('Sheet not found. Check the link.');
      rethrow;
    }
  }

  @override
  Future<SpreadsheetInfo> getInfo(String spreadsheetId) async {
    final data = await _get('/$spreadsheetId', {
      'fields': 'properties.title,sheets.properties(sheetId,title,index,gridProperties.rowCount)',
    });
    return SpreadsheetInfo(
      title: (data['properties'] as Map?)?['title'] as String? ?? '',
      tabs: [
        for (final s in (data['sheets'] as List? ?? const []))
          _tabInfo((s as Map)['properties'] as Map),
      ],
    );
  }

  static SheetTabInfo _tabInfo(Map p) => SheetTabInfo(
        sheetId: p['sheetId'] as int? ?? 0,
        title: p['title'] as String? ?? '',
        index: p['index'] as int? ?? 0,
        rowCount: (p['gridProperties'] as Map?)?['rowCount'] as int? ?? 0,
      );

  @override
  Future<GridTab> readTab(String spreadsheetId, SheetTabInfo tab) async {
    final data = await _get('/$spreadsheetId', {
      'ranges': _a1(tab.title, 'A1:F'),
      'includeGridData': true,
      'fields': 'sheets(properties(sheetId,title,index),merges,'
          'data(startRow,rowData(values(effectiveValue)),'
          'rowMetadata(developerMetadata(metadataKey,metadataValue))))',
    });
    return gridFromResponse(data, tab);
  }

  /// Parses a `spreadsheets.get` response with grid data. Public for tests.
  static GridTab gridFromResponse(Map<String, dynamic> data, SheetTabInfo tab) {
    final sheet = ((data['sheets'] as List?)?.firstOrNull as Map?) ?? const {};
    final grid = ((sheet['data'] as List?)?.firstOrNull as Map?) ?? const {};
    final startRow = grid['startRow'] as int? ?? 0;
    final rows = <List<Object?>>[];
    for (final row in (grid['rowData'] as List? ?? const [])) {
      rows.add([
        for (final cell in ((row as Map)['values'] as List? ?? const []))
          _cellValue(((cell as Map)['effectiveValue'] as Map?)),
      ]);
    }
    final tags = <int, String>{};
    final metadata = grid['rowMetadata'] as List? ?? const [];
    for (var i = 0; i < metadata.length; i++) {
      for (final m in ((metadata[i] as Map)['developerMetadata'] as List? ?? const [])) {
        if ((m as Map)['metadataKey'] == TagKeys.expenseId) tags[startRow + i] = '${m['metadataValue']}';
      }
    }
    final merges = [
      for (final m in (sheet['merges'] as List? ?? const []))
        GridRange(
          (m as Map)['startRowIndex'] as int? ?? 0,
          m['endRowIndex'] as int? ?? 0,
          m['startColumnIndex'] as int? ?? 0,
          m['endColumnIndex'] as int? ?? 0,
        ),
    ];
    return GridTab(
      sheetId: tab.sheetId,
      title: tab.title,
      index: tab.index,
      rows: [...List.generate(startRow, (_) => <Object?>[]), ...rows],
      merges: merges,
      rowTags: tags,
    );
  }

  static Object? _cellValue(Map? value) {
    if (value == null) return null;
    return value['numberValue'] ?? value['stringValue'] ?? value['boolValue'];
  }

  @override
  Future<Map<int, String>> readMonthColors(String spreadsheetId) async {
    try {
      final data = await _get('/$spreadsheetId/values/${Uri.encodeComponent(_a1(legendTab, 'A1:C40'))}', const {});
      return monthColorsFromValues((data['values'] as List? ?? const []).cast<List>());
    } on SheetAccessException {
      rethrow;
    } catch (_) {
      return const {}; // No legend tab: new rows keep the inherited colour.
    }
  }

  /// "January | Winter | #E3F2FD" rows -> {1: '#E3F2FD'}. Public for tests.
  static Map<int, String> monthColorsFromValues(List<List> rows) {
    final colors = <int, String>{};
    final hex = RegExp(r'^#?([0-9A-Fa-f]{6})$');
    for (final row in rows) {
      if (row.isEmpty) continue;
      final month = SheetText.parseMonth('${row.first}');
      final match = row.length > 2 ? hex.firstMatch('${row[2]}'.trim()) : null;
      if (month != null && match != null) colors[month] = '#${match.group(1)!.toUpperCase()}';
    }
    return colors;
  }

  @override
  Future<void> apply(String spreadsheetId, List<SheetEdit> edits) => _guard(() async {
        if (edits.isEmpty) return;
        await _dio.post<void>('/$spreadsheetId:batchUpdate', data: {
          'requests': [for (final e in edits) SheetEditJson.request(e)],
        });
      });

  @override
  Future<int?> findTaggedSheetId(String spreadsheetId, String expenseId) => _guard(() async {
        final response = await _dio.post<Map<String, dynamic>>('/$spreadsheetId/developerMetadata:search', data: {
          'dataFilters': [
            {'developerMetadataLookup': TagKeys.lookup(expenseId)},
          ],
        });
        final matched = response.data?['matchedDeveloperMetadata'] as List? ?? const [];
        if (matched.isEmpty) return null;
        final location = ((matched.first as Map)['developerMetadata'] as Map)['location'] as Map?;
        return ((location?['dimensionRange'] as Map?)?['sheetId'] as int?) ?? location?['sheetId'] as int?;
      });

  @override
  Future<String> copyToNewSpreadsheet({
    required String fromSpreadsheetId,
    required List<SheetTabInfo> tabs,
    required String title,
  }) =>
      _guard(() async {
        final created = await _dio.post<Map<String, dynamic>>('', data: {
          'properties': {'title': title},
        });
        final id = created.data!['spreadsheetId'] as String;
        // A new spreadsheet always has one empty tab; it goes once the
        // copies are in (a spreadsheet cannot be left with no tab).
        final placeholder = ((created.data!['sheets'] as List).first as Map)['properties']['sheetId'] as int;

        final renames = <Map<String, dynamic>>[];
        for (final tab in [...tabs]..sort((a, b) => a.index.compareTo(b.index))) {
          final copy = await _dio.post<Map<String, dynamic>>(
            '/$fromSpreadsheetId/sheets/${tab.sheetId}:copyTo',
            data: {'destinationSpreadsheetId': id},
          );
          // Copies arrive as "Copy of …".
          renames.add({
            'updateSheetProperties': {
              'properties': {'sheetId': copy.data!['sheetId'], 'title': tab.title},
              'fields': 'title',
            },
          });
        }
        await _dio.post<void>('/$id:batchUpdate', data: {
          'requests': [
            ...renames,
            {
              'deleteSheet': {'sheetId': placeholder},
            },
          ],
        });
        return id;
      });
}

abstract final class TagKeys {
  static const expenseId = 'expenseTrackerId';

  static Map<String, dynamic> lookup(String id) => {'metadataKey': expenseId, 'metadataValue': id};
}

/// [SheetEdit] -> Sheets API `batchUpdate` request.
abstract final class SheetEditJson {
  static Map<String, dynamic> _range(int sheetId, GridRange r) => {
        'sheetId': sheetId,
        'startRowIndex': r.startRow,
        'endRowIndex': r.endRow,
        'startColumnIndex': r.startCol,
        'endColumnIndex': r.endCol,
      };

  static Map<String, dynamic> _rows(int sheetId, int start, int end) =>
      {'sheetId': sheetId, 'dimension': 'ROWS', 'startIndex': start, 'endIndex': end};

  static Map<String, dynamic> _value(Object? v) => switch (v) {
        null => <String, dynamic>{},
        num() => {'userEnteredValue': {'numberValue': v}},
        bool() => {'userEnteredValue': {'boolValue': v}},
        _ => {'userEnteredValue': {'stringValue': '$v'}},
      };

  static Map<String, double> _color(String hex) {
    final v = int.parse(hex.replaceFirst('#', ''), radix: 16);
    double c(int shift) => double.parse((((v >> shift) & 0xFF) / 255).toStringAsFixed(4));
    return {'red': c(16), 'green': c(8), 'blue': c(0)};
  }

  static Map<String, dynamic> request(SheetEdit edit) => switch (edit) {
        InsertRows(:final sheetId, :final at, :final count, :final inheritFromBefore) => {
            'insertDimension': {'range': _rows(sheetId, at, at + count), 'inheritFromBefore': inheritFromBefore},
          },
        DeleteRows(:final sheetId, :final start, :final end) => {
            'deleteDimension': {'range': _rows(sheetId, start, end)},
          },
        SetValues(:final sheetId, :final row, :final col, :final values) => {
            'updateCells': {
              'start': {'sheetId': sheetId, 'rowIndex': row, 'columnIndex': col},
              'rows': [
                for (final r in values) {'values': [for (final v in r) _value(v)]},
              ],
              // Only values: formatting stays as the sheet has it.
              'fields': 'userEnteredValue',
            },
          },
        MergeCells(:final sheetId, :final range) => {
            'mergeCells': {'range': _range(sheetId, range), 'mergeType': 'MERGE_ALL'},
          },
        UnmergeCells(:final sheetId, :final range) => {
            'unmergeCells': {'range': _range(sheetId, range)},
          },
        SetRowColor(:final sheetId, :final start, :final end, :final color) => {
            'repeatCell': {
              'range': _range(sheetId, GridRange(start, end, 0, GridTab.columns)),
              'cell': {'userEnteredFormat': {'backgroundColor': _color(color)}},
              'fields': 'userEnteredFormat.backgroundColor',
            },
          },
        TagRow(:final sheetId, :final row, :final expenseId) => {
            'createDeveloperMetadata': {
              'developerMetadata': {
                ...TagKeys.lookup(expenseId),
                'location': {'dimensionRange': _rows(sheetId, row, row + 1)},
                'visibility': 'DOCUMENT',
              },
            },
          },
        UntagAll() => {
            'deleteDeveloperMetadata': {
              'dataFilter': {
                'developerMetadataLookup': {'metadataKey': TagKeys.expenseId},
              },
            },
          },
        UntagExpense(:final expenseId) => {
            'deleteDeveloperMetadata': {
              'dataFilter': {'developerMetadataLookup': TagKeys.lookup(expenseId)},
            },
          },
        AddTabCopy(:final sheetId, :final newSheetId, :final title, :final index) => {
            'duplicateSheet': {
              'sourceSheetId': sheetId,
              'newSheetId': newSheetId,
              'newSheetName': title,
              'insertSheetIndex': index,
            },
          },
      };
}
