import 'package:rent_solution/core/permissions/access_guard.dart';
import 'package:rent_solution/core/permissions/permission_matrix.dart';
import 'package:rent_solution/data/sync/sync_scopes.dart';

/// Decides whether the SENDER of an incoming record was allowed to make that kind of change.
/// The relay only knows who may reach a scope; what a person may do with it is checked here, on
/// every device, before a record is applied.
abstract interface class SenderPolicy {
  /// True when [senderUid] may write [row] of [table] in [scope].
  bool mayWrite(String senderUid, String table, Map<String, Object?> row, SyncScope scope);
}

/// Accepts everything (tests, or while the member directory is not available yet).
class AllowAllSenders implements SenderPolicy {
  /// Creates the policy.
  const AllowAllSenders();

  @override
  bool mayWrite(String senderUid, String table, Map<String, Object?> row, SyncScope scope) => true;
}

/// Checks the sender against the organization's member directory (uid -> access).
/// The check is by table, not by field: it cannot tell a first save from a later edit.
class DirectorySenderPolicy implements SenderPolicy {
  /// Creates the policy for the ACTIVE members in [members].
  const DirectorySenderPolicy(this.members);

  /// Active members.
  final Map<String, MemberAccess> members;

  Permission _needed(String table, Map<String, Object?> row) {
    if (row['deleted_at'] != null && table != 'deleted_archives') {
      return Permission.deleteAny;
    }
    switch (table) {
      case 'org_profiles':
        return Permission.settingsManage;
      case 'properties':
      case 'units':
        return Permission.propertyWrite;
      case 'tenants':
      case 'household_members':
        return Permission.tenantWrite;
      case 'payments':
        return Permission.paymentCreate;
      case 'extra_charges':
        return Permission.chargeWrite;
      case 'expenses':
        return Permission.expenseCreate;
      case 'household_vaults':
      case 'tenant_vaults':
      case 'ocr_scans':
        return Permission.tenantSensitiveWrite;
      case 'documents':
        return row['type'] == 'photo' ? Permission.tenantWrite : Permission.tenantSensitiveWrite;
      case 'legal_records':
      case 'erasure_requests':
        return Permission.legalRecords;
      case 'police_shares':
        return Permission.policeShare;
      default:
        return Permission.deleteAny;
    }
  }

  @override
  bool mayWrite(String senderUid, String table, Map<String, Object?> row, SyncScope scope) {
    final access = members[senderUid];
    if (access == null) {
      return false;
    }
    final needed = _needed(table, row);
    final propertyId = scope.type == 'property' ? scope.id : scope.propertyId;
    try {
      final guard = AccessGuard(access);
      if (propertyId == null) {
        guard.require(needed);
      } else {
        guard.requireInProperty(needed, propertyId);
      }
      return true;
    } on PermissionDenied {
      return false;
    }
  }
}
