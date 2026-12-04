import 'package:drift/drift.dart';
import 'package:rent_solution/data/local/database.dart';

/// Which key scope a record belongs to.
class SyncScope {
  /// Creates a scope.
  const SyncScope(this.type, this.id, {this.propertyId});

  /// org, property, tenant or vault.
  final String type;

  /// Scope id (organization id for org and vault).
  final String id;

  /// For tenant scope: the tenant's property (used by the relay rules).
  final String? propertyId;

  /// Key ring name: `org`, `vault`, `property:<id>`, `tenant:<id>`.
  String get path => type == 'org' || type == 'vault' ? type : '$type:$id';

  /// The scope for a key ring name.
  static SyncScope fromPath(String path, String orgId) {
    if (path == 'org' || path == 'vault') {
      return SyncScope(path, orgId);
    }
    final i = path.indexOf(':');
    return SyncScope(path.substring(0, i), path.substring(i + 1));
  }
}

/// Tables that travel between devices, parents before children.
const syncTables = <String>[
  'org_profiles',
  'properties',
  'units',
  'tenants',
  'payments',
  'extra_charges',
  'expenses',
  'household_members',
  'household_vaults',
  'tenant_vaults',
  'documents',
  'ocr_scans',
  'legal_records',
  'police_shares',
  'erasure_requests',
  'deleted_archives',
];

/// The scope id a row names by itself (no database lookup), or null for scopes without one.
String? scopeIdOfRow(String table, Map<String, Object?> row) {
  switch (table) {
    case 'org_profiles':
      return row['org_id'] as String?;
    case 'properties':
      return row['id'] as String?;
    case 'units':
    case 'expenses':
      return row['property_id'] as String?;
    case 'tenants':
      return row['id'] as String?;
    case 'payments':
    case 'extra_charges':
    case 'household_members':
      return row['tenant_id'] as String?;
    default:
      return row['org_id'] as String?; // vault tables
  }
}

/// The scope type of a table.
String scopeTypeOf(String table) {
  switch (table) {
    case 'org_profiles':
      return 'org';
    case 'properties':
    case 'units':
    case 'expenses':
      return 'property';
    case 'tenants':
    case 'payments':
    case 'extra_charges':
    case 'household_members':
      return 'tenant';
    default:
      return 'vault';
  }
}

/// The scope of a LOCAL row (used when sending). Null when the row's parents are missing here.
Future<SyncScope?> resolveScope(AppDatabase db, String table, Map<String, Object?> row) async {
  final type = scopeTypeOf(table);
  final id = scopeIdOfRow(table, row);
  if (id == null) {
    return null;
  }
  if (type != 'tenant') {
    return SyncScope(type, id);
  }
  final found = await db.customSelect(
    'SELECT u.property_id AS property_id FROM tenants t JOIN units u ON u.id = t.unit_id '
    'WHERE t.id = ? AND t.org_id = ?',
    variables: [Variable.withString(id), Variable.withString(row['org_id']! as String)],
  ).getSingleOrNull();
  final propertyId = found?.read<String>('property_id');
  return propertyId == null ? null : SyncScope(type, id, propertyId: propertyId);
}
