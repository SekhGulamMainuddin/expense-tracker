import 'dart:async';

import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/sheet_sync/data/datasources/sheets_gateway.dart';
import 'package:expense_tracker/features/sheet_sync/data/sheet/grid_tab.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/domain/repositories/sheet_sync_repository.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/sheet_sync_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_http.dart';

class _CountingRepository implements SheetSyncRepository {
  final pending = StreamController<int>.broadcast();
  int syncs = 0;
  bool fail = false;

  @override
  Stream<int> watchPendingChanges() => pending.stream;

  @override
  ResultFuture<SyncReport> sync({bool fullScan = false}) async {
    syncs++;
    return fail ? Error(const ServerFailure('offline')) : Success(SyncReport());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  group('request JSON', () {
    test('row inserts copy formatting from the chosen side', () {
      expect(SheetEditJson.request(const InsertRows(6, 10, inheritFromBefore: false)), {
        'insertDimension': {
          'range': {'sheetId': 6, 'dimension': 'ROWS', 'startIndex': 10, 'endIndex': 11},
          'inheritFromBefore': false,
        },
      });
    });

    test('values only, never formatting; null clears a cell', () {
      final json = SheetEditJson.request(const SetValues(6, 4, 2, [
        ['1. Lunch', 120.5, null],
      ]));
      expect(json, {
        'updateCells': {
          'start': {'sheetId': 6, 'rowIndex': 4, 'columnIndex': 2},
          'rows': [
            {
              'values': [
                {'userEnteredValue': {'stringValue': '1. Lunch'}},
                {'userEnteredValue': {'numberValue': 120.5}},
                <String, dynamic>{},
              ],
            },
          ],
          'fields': 'userEnteredValue',
        },
      });
    });

    test('merges, colours, tags and tab copies', () {
      expect(SheetEditJson.request(const MergeCells(6, GridRange(2, 5, 1, 2)))['mergeCells'], {
        'range': {'sheetId': 6, 'startRowIndex': 2, 'endRowIndex': 5, 'startColumnIndex': 1, 'endColumnIndex': 2},
        'mergeType': 'MERGE_ALL',
      });
      final color = SheetEditJson.request(const SetRowColor(6, 3, 4, '#E3F2FD'))['repeatCell'] as Map;
      expect(color['cell'], {
        'userEnteredFormat': {'backgroundColor': {'red': 0.8902, 'green': 0.949, 'blue': 0.9922}},
      });
      expect(color['fields'], 'userEnteredFormat.backgroundColor');
      expect(SheetEditJson.request(const TagRow(6, 9, '42')), {
        'createDeveloperMetadata': {
          'developerMetadata': {
            'metadataKey': TagKeys.expenseId,
            'metadataValue': '42',
            'location': {'dimensionRange': {'sheetId': 6, 'dimension': 'ROWS', 'startIndex': 9, 'endIndex': 10}},
            'visibility': 'DOCUMENT',
          },
        },
      });
      expect(SheetEditJson.request(const AddTabCopy(6, newSheetId: 77, title: '2027 Expenditure', index: 4)), {
        'duplicateSheet': {'sourceSheetId': 6, 'newSheetId': 77, 'newSheetName': '2027 Expenditure', 'insertSheetIndex': 4},
      });
    });
  });

  group('app sheet requests', () {
    GoogleSheetsGateway gatewayFor(FakeHttp http) =>
        GoogleSheetsGateway(GoogleSheetsGateway.createDio(() async => 'token')..httpClientAdapter = http);

    test('a copy: create, copy each tab in order (source only read), rename, drop the placeholder', () async {
      var nextCopy = 900;
      final http = FakeHttp({
        'POST /v4/spreadsheets': (_) => {
              'spreadsheetId': 'new-id',
              'sheets': [
                {'properties': {'sheetId': 0, 'title': 'Sheet1'}},
              ],
            },
        'POST /v4/spreadsheets/src/sheets/6:copyTo': (_) => {'sheetId': nextCopy++, 'title': 'Copy of 2026 Expenditure'},
        'POST /v4/spreadsheets/src/sheets/5:copyTo': (_) => {'sheetId': nextCopy++, 'title': 'Copy of 2025 Expenditure'},
        'POST /v4/spreadsheets/new-id:batchUpdate': (_) => {},
      });

      final id = await gatewayFor(http).copyToNewSpreadsheet(
        fromSpreadsheetId: 'src',
        tabs: const [
          SheetTabInfo(sheetId: 6, title: '2026 Expenditure', index: 1, rowCount: 10),
          SheetTabInfo(sheetId: 5, title: '2025 Expenditure', index: 0, rowCount: 10),
        ],
        title: 'Expenditure (Expense Tracker)',
      );

      expect(id, 'new-id');
      expect(http.seen.map((r) => '${r.method} ${r.path}'), [
        'POST /v4/spreadsheets',
        'POST /v4/spreadsheets/src/sheets/5:copyTo',
        'POST /v4/spreadsheets/src/sheets/6:copyTo',
        'POST /v4/spreadsheets/new-id:batchUpdate',
      ]);
      expect(http.seen.first.body, {
        'properties': {'title': 'Expenditure (Expense Tracker)'},
      });
      expect(http.seen[1].body, {'destinationSpreadsheetId': 'new-id'});
      expect(http.seen.every((r) => !r.path.contains('/src:') && !r.path.endsWith('/src')), isTrue,
          reason: 'nothing is written to the source spreadsheet');
      final requests = (http.seen.last.body as Map)['requests'] as List;
      expect(requests[0]['updateSheetProperties'], {
        'properties': {'sheetId': 900, 'title': '2025 Expenditure'},
        'fields': 'title',
      });
      expect(requests[1]['updateSheetProperties']['properties'], {'sheetId': 901, 'title': '2026 Expenditure'});
      expect(requests.last, {
        'deleteSheet': {'sheetId': 0},
      });
    });

    test('a copy that is refused reports access, not a crash', () async {
      final http = FakeHttp({'POST /v4/spreadsheets': (_) => const FakeStatus(403)});

      expect(
        gatewayFor(http).copyToNewSpreadsheet(fromSpreadsheetId: 'src', tabs: const [], title: 't'),
        throwsA(isA<SheetAccessException>()),
      );
    });

    test('removing every app tag is one spreadsheet-wide request by key', () {
      expect(SheetEditJson.request(const UntagAll(6)), {
        'deleteDeveloperMetadata': {
          'dataFilter': {
            'developerMetadataLookup': {'metadataKey': TagKeys.expenseId},
          },
        },
      });
    });

    test('reading a tab includes the Category column (F)', () async {
      final http = FakeHttp({
        'GET /v4/spreadsheets/s1': (r) {
          expect(r.uri.queryParameters['ranges'], "'2026 Expenditure'!A1:F");
          return {
            'sheets': [
              {
                'data': [
                  {
                    'startRow': 0,
                    'rowData': [
                      {'values': [{}, {}, {}, {}, {}, {'effectiveValue': {'stringValue': 'Category'}}]},
                      {
                        'values': [
                          {'effectiveValue': {'stringValue': 'January'}},
                          {'effectiveValue': {'stringValue': '1st January'}},
                          {'effectiveValue': {'stringValue': '1. Lunch'}},
                          {'effectiveValue': {'numberValue': 120}},
                          {'effectiveValue': {'numberValue': 120}},
                          {'effectiveValue': {'stringValue': 'Food › Lunch'}},
                        ],
                      },
                    ],
                  },
                ],
              },
            ],
          };
        },
      });

      final tab = await gatewayFor(http)
          .readTab('s1', const SheetTabInfo(sheetId: 6, title: '2026 Expenditure', index: 0, rowCount: 2));

      expect(tab.text(1, 5), 'Food › Lunch');
    });
  });

  group('responses', () {
    test('grid data: values, merges and row tags line up with rows', () {
      final grid = GoogleSheetsGateway.gridFromResponse({
        'sheets': [
          {
            'merges': [
              {'startRowIndex': 1, 'endRowIndex': 3, 'startColumnIndex': 0, 'endColumnIndex': 1},
            ],
            'data': [
              {
                'rowData': [
                  {'values': [{'effectiveValue': {'stringValue': 'Month'}}]},
                  {
                    'values': [
                      {'effectiveValue': {'stringValue': 'January'}},
                      {'effectiveValue': {'stringValue': '1st January'}},
                      {'effectiveValue': {'stringValue': '1. Lunch'}},
                      {'effectiveValue': {'numberValue': 217}},
                    ],
                  },
                  {'values': [{}, {}, {'effectiveValue': {'stringValue': '2. Tea'}}, {'effectiveValue': {'numberValue': 15}}]},
                ],
                'rowMetadata': [
                  {},
                  {'developerMetadata': [{'metadataKey': TagKeys.expenseId, 'metadataValue': '7'}]},
                  {'developerMetadata': [{'metadataKey': 'somethingElse', 'metadataValue': 'x'}]},
                ],
              },
            ],
          },
        ],
      }, const SheetTabInfo(sheetId: 6, title: '2026 Expenditure', index: 1, rowCount: 1000));

      expect(grid.rows[1], ['January', '1st January', '1. Lunch', 217, null, null]);
      expect(grid.rows[2], [null, null, '2. Tea', 15, null, null]);
      expect(grid.merges, [const GridRange(1, 3, 0, 1)]);
      expect(grid.rowTags, {1: '7'});
    });

    test('month colours from the Color Code Rules tab', () {
      expect(GoogleSheetsGateway.monthColorsFromValues([
        ['Rules'],
        ['January', 'Winter', '#E3F2FD'],
        ['February', 'Winter', 'f3e5f5'],
        ['Not a month', 'x', '#FFFFFF'],
        ['March', 'Spring'],
      ]), {1: '#E3F2FD', 2: '#F3E5F5'});
    });
  });

  group('coordinator', () {
    test('a burst of changes becomes one sync', () async {
      final repo = _CountingRepository();
      final coordinator = SheetSyncCoordinator(repo, debounce: const Duration(milliseconds: 30))..start();

      for (var i = 1; i <= 5; i++) {
        repo.pending.add(i);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(repo.syncs, 1);
      await coordinator.stop();
    });

    test('an empty queue does not trigger a sync; resuming the app does', () async {
      final repo = _CountingRepository();
      final coordinator = SheetSyncCoordinator(repo, debounce: const Duration(milliseconds: 10))..start();

      repo.pending.add(0);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(repo.syncs, 0);

      coordinator.onAppResumed();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(repo.syncs, 1);
      await coordinator.stop();
    });

    test('after a failure, new changes wait for the backoff instead of retrying at once', () async {
      final repo = _CountingRepository()..fail = true;
      final coordinator = SheetSyncCoordinator(repo, debounce: const Duration(milliseconds: 10))..start();

      repo.pending.add(1);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(repo.syncs, 1);

      repo.pending.add(2);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(repo.syncs, 1, reason: 'backing off (1 minute)');
      await coordinator.stop();
    });
  });
}
