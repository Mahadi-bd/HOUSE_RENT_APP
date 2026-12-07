import 'package:flutter_test/flutter_test.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/data/sync/invite_code.dart';
import 'package:rent_solution/data/sync/invite_transport.dart';
import 'package:rent_solution/data/sync/key_transport.dart';

void main() {
  late InMemoryKeyServer server;
  late DateTime now;
  InMemoryInviteTransport as(String uid) => InMemoryInviteTransport(server, uid, clock: () => now);

  setUp(() {
    now = DateTime.utc(2026, 12, 6);
    server = InMemoryKeyServer()
      ..orgExists = true
      ..members['owner'] = const RosterEntry(uid: 'owner', role: Role.owner, status: 'active', vaultAccess: true)
      ..members['admin'] = const RosterEntry(uid: 'admin', role: Role.admin, status: 'active', vaultAccess: true)
      ..members['mgr'] = const RosterEntry(uid: 'mgr', role: Role.manager, status: 'active');
  });

  Future<InviteCode> invite(String by, {Role role = Role.manager, bool vault = false, Set<String> scope = const {}, String? tenant, String email = 'New@Example.com'}) =>
      createInviteCode(transport: as(by), orgId: 'org', orgName: 'Rahim Villa', email: email, role: role, vaultAccess: vault, propertyScope: scope, linkedTenantId: tenant);

  group('the one-line code', () {
    test('round trip keeps every field; the property list is sorted', () async {
      final c = await invite('owner', vault: true, scope: {'p2', 'p1'});
      final back = InviteCode.tryParse('  Join me:\n${c.encode()}  thanks ')!;
      expect(back.orgId, 'org');
      expect(back.orgName, 'Rahim Villa');
      expect(back.role, Role.manager);
      expect(back.vaultAccess, isTrue);
      expect(back.propertyScope, ['p1', 'p2']);
      expect(back.secretHash, c.secretHash);
      expect(c.encode(), startsWith('RS1.'));
    });

    test('rubbish, damaged codes and an owner role are not accepted', () {
      expect(InviteCode.tryParse('hello'), isNull);
      expect(InviteCode.tryParse('RS1.!!!notbase64'), isNull);
      expect(InviteCode.tryParse('RS1.e30='), isNull);
      final owner = InviteCode(orgId: 'o', inviteId: 'i', secret: 's', role: Role.owner, vaultAccess: true, orgName: 'n');
      expect(InviteCode.tryParse(owner.encode()), isNull);
    });

    test('the secret is not stored on the server, only its hash', () async {
      final c = await invite('owner');
      expect(c.secret, isNot(c.secretHash));
      expect(c.secretHash, hasLength(64));
    });
  });

  group('inviting', () {
    test('owner and admin can invite; a manager cannot; only the owner can invite an admin', () async {
      await invite('owner');
      await invite('admin');
      await expectLater(invite('mgr'), throwsStateError);
      await invite('owner', role: Role.admin);
      await expectLater(invite('admin', role: Role.admin), throwsStateError);
      await expectLater(invite('owner', role: Role.owner), throwsStateError);
    });

    test('a tenant invitation must name the tenant record', () async {
      await expectLater(invite('owner', role: Role.tenant), throwsStateError);
      await invite('owner', role: Role.tenant, tenant: 't1');
    });
  });

  group('joining', () {
    test('the invited email joins with exactly the invited role, scope and vault flag', () async {
      final c = await invite('owner', vault: true, scope: {'p1'});
      await as('newbie').acceptInvite(InviteCode.tryParse(c.encode())!, email: 'new@example.com');
      final m = server.members['newbie']!;
      expect(m.role, Role.manager);
      expect(m.vaultAccess, isTrue);
      expect(m.propertyScope, {'p1'});
      expect(m.active, isTrue);
    });

    test('a tenant joins linked to its own record', () async {
      final c = await invite('owner', role: Role.tenant, tenant: 't1');
      await as('ten').acceptInvite(c, email: 'new@example.com');
      expect(server.members['ten']!.linkedTenantId, 't1');
    });

    test('another email, a wrong secret, an expired or reused invitation are refused', () async {
      final c = await invite('owner');
      await expectLater(as('x').acceptInvite(c, email: 'other@example.com'), throwsStateError);
      final wrong = InviteCode(orgId: 'org', inviteId: c.inviteId, secret: 'guess', role: c.role, vaultAccess: c.vaultAccess, orgName: 'n');
      await expectLater(as('x').acceptInvite(wrong, email: 'new@example.com'), throwsStateError);
      now = now.add(const Duration(days: 7));
      await expectLater(as('x').acceptInvite(c, email: 'new@example.com'), throwsStateError);
      now = DateTime.utc(2026, 12, 6);
      await as('x').acceptInvite(c, email: 'new@example.com');
      await expectLater(as('y').acceptInvite(c, email: 'new@example.com'), throwsStateError);
    });

    test('changing the role, vault flag, scope or tenant inside the code makes the server refuse it', () async {
      final c = await invite('owner', scope: {'p1'});
      InviteCode edit({Role? role, bool? vault, Set<String>? scope, String? tenant}) => InviteCode(
            orgId: c.orgId, inviteId: c.inviteId, secret: c.secret, orgName: c.orgName,
            role: role ?? c.role, vaultAccess: vault ?? c.vaultAccess,
            propertyScope: scope ?? c.propertyScope.toSet(), linkedTenantId: tenant,
          );
      for (final bad in [edit(role: Role.admin), edit(vault: true), edit(scope: {'p1', 'p2'}), edit(scope: <String>{}), edit(tenant: 't1')]) {
        await expectLater(as('x').acceptInvite(bad, email: 'new@example.com'), throwsStateError);
      }
      expect(server.members.containsKey('x'), isFalse);
    });

    test('somebody who is already a member cannot join again', () async {
      final c = await invite('owner');
      await expectLater(as('mgr').acceptInvite(c, email: 'new@example.com'), throwsStateError);
    });
  });
}
