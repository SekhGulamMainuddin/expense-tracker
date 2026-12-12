import 'package:json_annotation/json_annotation.dart';

part 'backup_manifest.g.dart';

/// A file in the Drive app folder that belongs to the backup.
@JsonSerializable()
class BackupFileRef {
  BackupFileRef({
    required this.fileId,
    required this.name,
    required this.sizeBytes,
    required this.createdAt,
  });

  final String fileId;
  final String name;
  final int sizeBytes;
  final DateTime createdAt;

  factory BackupFileRef.fromJson(Map<String, dynamic> json) =>
      _$BackupFileRefFromJson(json);

  Map<String, dynamic> toJson() => _$BackupFileRefToJson(this);
}

/// `backup_manifest.json`: the single source of truth for what the backup
/// consists of. It is always written last, so a run that dies halfway leaves
/// the previous manifest, and therefore a complete, consistent backup.
@JsonSerializable(explicitToJson: true)
class BackupManifest {
  BackupManifest({
    required this.format,
    required this.schemaVersion,
    required this.generation,
    required this.snapshot,
    required this.deltas,
    required this.updatedAt,
  });

  static const int currentFormat = 1;
  static const String fileName = 'backup_manifest.json';

  final int format;

  /// Schema of the database the snapshot was taken from.
  final int schemaVersion;

  /// Changes whenever a new snapshot replaces the old one. A device whose
  /// local generation matches can catch up with deltas alone.
  final String generation;

  final BackupFileRef snapshot;

  /// Applied in list order on top of [snapshot].
  final List<BackupFileRef> deltas;

  final DateTime updatedAt;

  int get totalBytes =>
      snapshot.sizeBytes + deltas.fold<int>(0, (sum, d) => sum + d.sizeBytes);

  int get deltaBytes => totalBytes - snapshot.sizeBytes;

  BackupManifest withDelta(BackupFileRef delta, DateTime now) => BackupManifest(
        format: format,
        schemaVersion: schemaVersion,
        generation: generation,
        snapshot: snapshot,
        deltas: [...deltas, delta],
        updatedAt: now,
      );

  factory BackupManifest.fromJson(Map<String, dynamic> json) =>
      _$BackupManifestFromJson(json);

  Map<String, dynamic> toJson() => _$BackupManifestToJson(this);
}

/// One changed row. [row] holds every column by SQL name; `null` means the
/// row was deleted.
@JsonSerializable()
class BackupRowChange {
  BackupRowChange({required this.table, required this.key, required this.row});

  final String table;
  final String key;
  final Map<String, dynamic>? row;

  factory BackupRowChange.fromJson(Map<String, dynamic> json) =>
      _$BackupRowChangeFromJson(json);

  Map<String, dynamic> toJson() => _$BackupRowChangeToJson(this);
}

/// Contents of a `delta_<generation>_<index>.json.gz` file.
@JsonSerializable(explicitToJson: true)
class BackupDelta {
  BackupDelta({
    required this.format,
    required this.schemaVersion,
    required this.generation,
    required this.index,
    required this.changes,
  });

  final int format;
  final int schemaVersion;
  final String generation;
  final int index;
  final List<BackupRowChange> changes;

  factory BackupDelta.fromJson(Map<String, dynamic> json) =>
      _$BackupDeltaFromJson(json);

  Map<String, dynamic> toJson() => _$BackupDeltaToJson(this);
}
