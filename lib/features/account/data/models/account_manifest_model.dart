import '../../domain/entities/account_manifest.dart';

/// `account.json` in the Drive app folder.
class AccountManifestModel {
  AccountManifestModel(this.entity);

  static const fileName = 'account.json';
  static const currentFormat = 1;

  final AccountManifest entity;

  factory AccountManifestModel.fromJson(Map<String, dynamic> json) {
    SheetRef? sheet(Object? v) => v is Map
        ? SheetRef(id: '${v['id']}', title: '${v['title'] ?? ''}')
        : null;
    return AccountManifestModel(AccountManifest(
      activeDeviceId: '${json['activeDeviceId'] ?? ''}',
      activeSince: DateTime.tryParse('${json['activeSince']}') ?? DateTime.fromMillisecondsSinceEpoch(0),
      importSheet: sheet(json['importSheet']),
      appSheet: sheet(json['appSheet']),
      categories: [
        for (final c in (json['categories'] as List? ?? const []))
          if (c is Map)
            ManifestCategory(id: (c['id'] as num).toInt(), title: '${c['title']}', parentId: (c['parentId'] as num?)?.toInt()),
      ],
      updatedAt: DateTime.tryParse('${json['updatedAt']}') ?? DateTime.fromMillisecondsSinceEpoch(0),
    ));
  }

  Map<String, dynamic> toJson() => {
        'format': currentFormat,
        'activeDeviceId': entity.activeDeviceId,
        'activeSince': entity.activeSince.toUtc().toIso8601String(),
        'importSheet': _sheet(entity.importSheet),
        'appSheet': _sheet(entity.appSheet),
        'categories': [
          for (final c in entity.categories) {'id': c.id, 'title': c.title, 'parentId': c.parentId},
        ],
        'updatedAt': entity.updatedAt.toUtc().toIso8601String(),
      };

  static Map<String, String>? _sheet(SheetRef? s) => s == null ? null : {'id': s.id, 'title': s.title};
}
