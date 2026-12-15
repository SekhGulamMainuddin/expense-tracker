import 'dart:convert';

import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';

import '../models/account_manifest_model.dart';

/// `account.json` in the Drive app folder, next to the backup files.
abstract interface class AccountRemoteDataSource {
  Future<({AccountManifestModel manifest, String fileId})?> read();

  Future<void> write(AccountManifestModel manifest, {String? existingFileId});
}

class DriveAccountRemoteDataSource implements AccountRemoteDataSource {
  DriveAccountRemoteDataSource(this._drive);

  final DriveRemoteDataSource _drive;

  @override
  Future<({AccountManifestModel manifest, String fileId})?> read() async {
    final found = await _drive.findFile(query: "name = '${AccountManifestModel.fileName}' and trashed = false");
    if (found.files.isEmpty) return null;
    final fileId = found.files.first.id;
    final bytes = await _drive.downloadBinary(fileId: fileId);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    return (manifest: AccountManifestModel.fromJson(json), fileId: fileId);
  }

  @override
  Future<void> write(AccountManifestModel manifest, {String? existingFileId}) async {
    final body = jsonEncode(manifest.toJson());
    if (existingFileId != null) {
      await _drive.updateFileContent(fileId: existingFileId, body: body);
      return;
    }
    await _drive.uploadMultipartFile(
      metadata: jsonEncode({
        'name': AccountManifestModel.fileName,
        'parents': ['appDataFolder'],
      }),
      body: body,
    );
  }
}
