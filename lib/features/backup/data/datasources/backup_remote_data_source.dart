import 'dart:convert';

import 'package:expense_tracker/features/profile/data/datasources/drive_remote_data_source.dart';

import '../models/backup_manifest.dart';

/// A file in the Drive app folder.
typedef RemoteFile = ({String id, String name});

/// File storage for the backup. Kept behind an interface so the backup logic
/// can be tested against an in-memory store.
abstract interface class BackupRemoteDataSource {
  /// The manifest and its file id, or `null` if none exists.
  Future<({BackupManifest manifest, String fileId})?> readManifest();

  /// Creates the manifest when [existingFileId] is `null`, else overwrites it.
  Future<void> writeManifest(BackupManifest manifest, {String? existingFileId});

  /// Uploads a new file and returns its id.
  Future<String> upload(String name, List<int> bytes);

  Future<List<int>> download(String fileId);

  Future<void> delete(String fileId);

  /// Every file in the app folder (backup files, manifest and legacy copy).
  Future<List<RemoteFile>> listFiles();
}

class DriveBackupRemoteDataSource implements BackupRemoteDataSource {
  DriveBackupRemoteDataSource(this._drive);

  final DriveRemoteDataSource _drive;

  static const _appFolder = 'appDataFolder';

  @override
  Future<({BackupManifest manifest, String fileId})?> readManifest() async {
    final found = await _drive.findFile(
      query: "name = '${BackupManifest.fileName}' and trashed = false",
    );
    if (found.files.isEmpty) return null;
    final fileId = found.files.first.id;
    final bytes = await _drive.downloadBinary(fileId: fileId);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    return (manifest: BackupManifest.fromJson(json), fileId: fileId);
  }

  @override
  Future<void> writeManifest(BackupManifest manifest, {String? existingFileId}) async {
    final body = jsonEncode(manifest.toJson());
    if (existingFileId != null) {
      await _drive.updateFileContent(fileId: existingFileId, body: body);
      return;
    }
    await _drive.uploadMultipartFile(
      metadata: jsonEncode({'name': BackupManifest.fileName, 'parents': [_appFolder]}),
      body: body,
    );
  }

  @override
  Future<String> upload(String name, List<int> bytes) async {
    final file = await _drive.uploadMultipartBinary(
      metadata: jsonEncode({'name': name, 'parents': [_appFolder]}),
      bytes: bytes,
    );
    return file.id;
  }

  @override
  Future<List<int>> download(String fileId) => _drive.downloadBinary(fileId: fileId);

  @override
  Future<void> delete(String fileId) => _drive.deleteFile(fileId: fileId);

  @override
  Future<List<RemoteFile>> listFiles() async {
    final found = await _drive.findFile(
      query: 'trashed = false',
      fields: 'files(id,name)',
      pageSize: 1000,
    );
    return [for (final f in found.files) (id: f.id, name: f.name)];
  }
}
