import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/data/sync/relay.dart';

/// The queries a member's device runs. They match the server rules exactly: staff with a property
/// list ask property by property, a tenant asks only for its own record.
List<PullQuery> pullPlan(AccessProfile who) {
  final queries = <PullQuery>[const PullQuery('org')];
  switch (who.role) {
    case Role.owner:
    case Role.admin:
      queries
        ..add(const PullQuery('vault'))
        ..add(const PullQuery('property'))
        ..add(const PullQuery('tenant'));
    case Role.manager:
    case Role.caretaker:
      if (who.vaultAccess) {
        queries.add(const PullQuery('vault'));
      }
      if (who.propertyIds.isEmpty) {
        queries
          ..add(const PullQuery('property'))
          ..add(const PullQuery('tenant'));
      } else {
        for (final p in who.propertyIds) {
          queries
            ..add(PullQuery('property', scopeId: p))
            ..add(PullQuery('tenant', propertyId: p));
        }
      }
    case Role.tenant:
      final own = who.linkedTenantId;
      if (own != null) {
        queries.add(PullQuery('tenant', scopeId: own));
      }
  }
  return queries;
}
