import 'package:drift/drift.dart' show Variable;
import 'package:rent_solution/data/local/database.dart';

/// Where a changed row belongs on the relay.
class ScopeInfo {
  /// Creates the scope.
  const ScopeInfo(this.type, this.id, [this.propertyId]);

  /// `org`, `property`, `tenant` or `vault`.
  final String type;

  /// Scope id.
  final String id;

  /// Property of the record, when known.
  final String? propertyId;

  /// The name used by the key hierarchy: `org`, `vault`, `property:<id>`, `tenant:<id>`.
  String get keyPath => (type == 'org' || type == 'vault') ? type : '$type:$id';
}

/// Which tables travel through the relay, and into which scope each row goes. Files, the audit log,
/// the archive, OCR scans and erasure records stay on the device where they were made.
abstract final class SyncTables {
  /// Tables that sync, in a sensible order.
  static const names = [
    'properties',
    'units',
    'tenants',
    'payments',
    'extra_charges',
    'expenses',
    'household_members',
    'org_profiles',
    'tenant_vaults',
    'household_vaults',
    'police_shares',
    'legal_records',
  ];

  /// The scope of [row] without any database lookup, or null for an unknown table.
  static ScopeInfo? scopeOf(String table, Map<String, Object?> row, String orgId) {
    String? s(String key) => row[key] as String?;
    switch (table) {
      case 'properties':
        return ScopeInfo('property', s('id') ?? '', s('id'));
      case 'units':
      case 'expenses':
        return ScopeInfo('property', s('property_id') ?? '', s('property_id'));
      case 'tenants':
        return ScopeInfo('tenant', s('id') ?? '');
      case 'payments':
      case 'extra_charges':
      case 'household_members':
        return ScopeInfo('tenant', s('tenant_id') ?? '');
      case 'org_profiles':
        return ScopeInfo('org', orgId);
      case 'tenant_vaults':
      case 'household_vaults':
      case 'police_shares':
      case 'legal_records':
        return ScopeInfo('vault', orgId);
      default:
        return null;
    }
  }

  /// The scope including the property of tenant records (looked up in the local database).
  static Future<ScopeInfo?> resolve(AppDatabase db, String table, Map<String, Object?> row, String orgId) async {
    final base = scopeOf(table, row, orgId);
    if (base == null || base.type != 'tenant') {
      return base;
    }
    final tenantId = base.id;
    final found = await db.customSelect(
      'SELECT u.property_id AS property_id FROM tenants t JOIN units u ON u.id = t.unit_id '
      'WHERE t.id = ? AND t.org_id = ?',
      variables: [Variable.withString(tenantId), Variable.withString(orgId)],
    ).getSingleOrNull();
    final property = found?.read<String>('property_id');
    return property == null ? null : ScopeInfo('tenant', tenantId, property);
  }
}
