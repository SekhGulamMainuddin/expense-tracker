/// A Google Sheet the account uses.
class SheetRef {
  const SheetRef({required this.id, required this.title});

  final String id;
  final String title;
}

/// A category ("type") or subcategory ("subtype", [parentId] set).
class ManifestCategory {
  const ManifestCategory({required this.id, required this.title, required this.parentId});

  final int id;
  final String title;
  final int? parentId;
}

/// The account's own record on Drive (app-private folder): which phone is
/// the active one, which sheets the account uses, and its categories. One
/// per Google account, shared by every phone that signs in to it.
class AccountManifest {
  const AccountManifest({
    required this.activeDeviceId,
    required this.activeSince,
    required this.importSheet,
    required this.appSheet,
    required this.categories,
    required this.updatedAt,
  });

  /// Firebase Installation ID of the phone allowed to write. Another phone
  /// signing in replaces it; the old phone then signs itself out.
  final String activeDeviceId;
  final DateTime activeSince;

  /// The user's own sheet, read once at import and never written to.
  final SheetRef? importSheet;

  /// The sheet the app created and keeps in sync.
  final SheetRef? appSheet;
  final List<ManifestCategory> categories;
  final DateTime updatedAt;

  AccountManifest copyWith({
    String? activeDeviceId,
    DateTime? activeSince,
    SheetRef? Function()? importSheet,
    SheetRef? Function()? appSheet,
    List<ManifestCategory>? categories,
    DateTime? updatedAt,
  }) =>
      AccountManifest(
        activeDeviceId: activeDeviceId ?? this.activeDeviceId,
        activeSince: activeSince ?? this.activeSince,
        importSheet: importSheet == null ? this.importSheet : importSheet(),
        appSheet: appSheet == null ? this.appSheet : appSheet(),
        categories: categories ?? this.categories,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// Whether this phone may still write for the account.
sealed class DeviceCheck {}

/// This phone is the active one.
final class DeviceActive extends DeviceCheck {}

/// Another phone signed in after this one ([since] when).
final class DeviceReplaced extends DeviceCheck {
  DeviceReplaced(this.since);

  final DateTime since;
}

/// Could not tell (offline, Drive unreachable): check again later.
final class DeviceUnknown extends DeviceCheck {
  DeviceUnknown(this.reason);

  final String reason;
}
