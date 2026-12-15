import 'package:expense_tracker/features/account/data/datasources/account_remote_data_source.dart';
import 'package:expense_tracker/features/account/data/models/account_manifest_model.dart';
import 'package:expense_tracker/features/account/domain/entities/account_manifest.dart';
import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_http.dart';

void main() {
  DriveAccountRemoteDataSource remoteFor(FakeHttp http) => DriveAccountRemoteDataSource(
      DriveRemoteDataSource(DriveRemoteDataSource.createDio(() async => 'token')..httpClientAdapter = http));

  final manifest = AccountManifestModel(AccountManifest(
    activeDeviceId: 'fid-1',
    activeSince: DateTime.utc(2026, 12, 15, 10),
    importSheet: const SheetRef(id: 'orig', title: 'Expenditure'),
    appSheet: const SheetRef(id: 'app', title: 'Expenditure (Expense Tracker)'),
    categories: const [
      ManifestCategory(id: 1, title: 'Food', parentId: null),
      ManifestCategory(id: 2, title: 'Snacks', parentId: 1),
    ],
    updatedAt: DateTime.utc(2026, 12, 15, 11),
  ));

  test('looks for account.json in the private app folder only', () async {
    final http = FakeHttp({'GET /drive/v3/files': (_) => {'files': []}});

    expect(await remoteFor(http).read(), isNull);

    final query = http.seen.single.uri.queryParameters;
    expect(query['spaces'], 'appDataFolder');
    expect(query['q'], contains("name = 'account.json'"));
  });

  test('reads it back whole', () async {
    final http = FakeHttp({
      'GET /drive/v3/files': (_) => {
            'files': [
              {'id': 'f1', 'name': 'account.json'},
            ],
          },
      'GET /drive/v3/files/f1': (_) => manifest.toJson(),
    });

    final read = (await remoteFor(http).read())!;

    expect(read.fileId, 'f1');
    final e = read.manifest.entity;
    expect(e.activeDeviceId, 'fid-1');
    expect(e.activeSince, DateTime.utc(2026, 12, 15, 10));
    expect((e.importSheet?.id, e.appSheet?.title), ('orig', 'Expenditure (Expense Tracker)'));
    expect(e.categories.map((c) => (c.title, c.parentId)), [('Food', null), ('Snacks', 1)]);
  });

  test('a first write creates it in the app folder; later writes replace its content', () async {
    final http = FakeHttp({
      'POST /upload/drive/v3/files': (_) => {'id': 'f1', 'name': 'account.json'},
      'PATCH /upload/drive/v3/files/f1': (_) => {'id': 'f1', 'name': 'account.json'},
    });
    final remote = remoteFor(http);

    await remote.write(manifest);
    await remote.write(manifest, existingFileId: 'f1');

    final created = '${http.seen[0].body}';
    expect(created, contains('"parents":["appDataFolder"]'));
    expect(created, contains('"name":"account.json"'));
    expect(created, contains('"activeDeviceId":"fid-1"'));
    expect(http.seen[1].method, 'PATCH');
    expect('${http.seen[1].body}', contains('fid-1'));
  });

  test('an older or partial file still reads, without inventing sheets', () {
    final e = AccountManifestModel.fromJson({'activeDeviceId': 'x'}).entity;

    expect(e.activeDeviceId, 'x');
    expect(e.importSheet, isNull);
    expect(e.appSheet, isNull);
    expect(e.categories, isEmpty);
  });
}
