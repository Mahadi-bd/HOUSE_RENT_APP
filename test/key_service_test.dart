import 'package:flutter_test/flutter_test.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/sync/key_service.dart';
import 'package:rent_solution/data/sync/key_transport.dart';
import 'package:rent_solution/data/sync/relay.dart';
import 'package:rent_solution/data/sync/sync_engine.dart';

import 'helpers.dart';

class FailingRemoval extends InMemoryKeyTransport {
  FailingRemoval(super.server, super.uid);

  @override
  Future<void> removeMember({
    required RosterEntry member,
    required String newStatus,
    required int newEpoch,
    required Map<String, GrantEnvelope> grants,
  }) async => throw StateError('server said no');
}

class Phone {
  Phone(this.server, this.uid, {KeyTransport? transport, AppDatabase? database})
      : db = database ?? memoryDb(),
        ring = KeyRing(),
        store = MemoryKeyValueStore() {
    service = KeyService(
      orgId: 'org',
      uid: uid,
      transport: transport ?? InMemoryKeyTransport(server, uid),
      ring: ring,
      store: store,
      db: db,
    );
  }

  final InMemoryKeyServer server;
  final String uid;
  final AppDatabase db;
  final KeyRing ring;
  final MemoryKeyValueStore store;
  late final KeyService service;
}

void main() {
  late InMemoryKeyServer server;
  late Phone owner;
  late Phone mgr;
  late Phone vault;
  late Phone care;
  late Phone tenant;
  late ({String propertyId, String unitId, String tenantId}) t1;

  setUp(() async {
    server = InMemoryKeyServer();
    final ownerDb = memoryDb();
    t1 = await seedTenant(ownerDb);
    owner = Phone(server, 'owner-uid', database: ownerDb);
    mgr = Phone(server, 'mgr-uid');
    vault = Phone(server, 'vault-uid');
    care = Phone(server, 'care-uid');
    tenant = Phone(server, 'ten-uid');
    await InMemoryKeyTransport(server, 'owner-uid').ensureOrganization(name: 'Org');
    server.members['mgr-uid'] = const RosterEntry(uid: 'mgr-uid', role: Role.manager, status: 'active');
    server.members['vault-uid'] = const RosterEntry(uid: 'vault-uid', role: Role.manager, status: 'active', vaultAccess: true);
    server.members['care-uid'] = RosterEntry(uid: 'care-uid', role: Role.caretaker, status: 'active', propertyScope: {t1.propertyId});
    server.members['ten-uid'] = RosterEntry(uid: 'ten-uid', role: Role.tenant, status: 'active', linkedTenantId: t1.tenantId);
  });
  tearDown(() async {
    for (final p in [owner, mgr, vault, care, tenant]) {
      await p.db.close();
    }
  });

  Future<void> everyonePublishes() async {
    for (final p in [owner, mgr, vault, care, tenant]) {
      await p.service.publishMyKey();
    }
  }

  test('the device key pair is made once and is the same after a restart', () async {
    final a = await mgr.service.ensureKeyPair();
    final again = KeyService(orgId: 'org', uid: 'mgr-uid', transport: InMemoryKeyTransport(server, 'mgr-uid'), ring: KeyRing(), store: mgr.store, db: mgr.db);
    final b = await again.ensureKeyPair();
    expect(b.publicKeyBase64, a.publicKeyBase64);
  });

  test('the owner hands out exactly the keys each role may have', () async {
    await everyonePublishes();
    expect(await owner.service.grantAll(), 5);
    for (final p in [owner, mgr, vault, care, tenant]) {
      expect(await p.service.refreshMyKeys(), isTrue, reason: p.uid);
    }
    final prop = 'property:${t1.propertyId}';
    final ten = 'tenant:${t1.tenantId}';
    expect(owner.ring.allScopes, {'org', 'vault', prop, ten});
    expect(mgr.ring.allScopes, {'org', prop, ten});
    expect(vault.ring.allScopes, {'org', 'vault', prop, ten});
    expect(care.ring.allScopes, {'org', prop, ten});
    expect(tenant.ring.allScopes, {'org', ten});
    // Every member holds the SAME key for a scope they share.
    expect(mgr.ring.keyFor(1, ten), owner.ring.keyFor(1, ten));
  });

  test('a second round writes only the bundles that changed', () async {
    await everyonePublishes();
    await owner.service.grantAll();
    expect(await owner.service.grantAll(), 0);
    final before = {for (final e in server.grants.entries) e.key: e.value.bundle};

    await seedTenant(owner.db, unitNo: 'B1'); // a second property with a tenant
    expect(await owner.service.grantAll(), 3); // owner, unscoped manager, vault manager
    expect(server.grants['care-uid']!.bundle, before['care-uid']);
    expect(server.grants['ten-uid']!.bundle, before['ten-uid']);
    expect(server.grants['mgr-uid']!.bundle, isNot(before['mgr-uid']));
  });

  test('somebody who has not published a key yet gets nothing until they do', () async {
    for (final p in [owner, vault, care, tenant]) {
      await p.service.publishMyKey();
    }
    expect(await owner.service.grantAll(), 4);
    expect(server.grants.containsKey('mgr-uid'), isFalse);
    await mgr.service.publishMyKey();
    expect(await owner.service.grantAll(), 1);
    expect(await mgr.service.refreshMyKeys(), isTrue);
  });

  test('only an Owner or Admin can hand out keys', () async {
    await everyonePublishes();
    await expectLater(mgr.service.grantAll(), throwsStateError);
    await expectLater(tenant.service.grantAll(), throwsStateError);
  });

  test('removing a member: everybody left gets new keys, the removed one does not', () async {
    await everyonePublishes();
    await owner.service.grantAll();
    for (final p in [mgr, vault, care, tenant]) {
      await p.service.refreshMyKeys();
    }
    await owner.service.removeMember('mgr-uid');

    expect(server.epoch, 2);
    expect(server.members['mgr-uid']!.status, 'revoked');
    expect(owner.ring.latestEpoch, 2);
    for (final p in [care, vault, tenant]) {
      expect(await p.service.refreshMyKeys(), isTrue, reason: p.uid);
      expect(p.ring.latestEpoch, 2, reason: p.uid);
    }
    // The removed member keeps epoch 1 and never learns epoch 2.
    expect(await mgr.service.refreshMyKeys(), isFalse);
    expect(mgr.ring.latestEpoch, 1);
    expect(mgr.ring.keyFor(2, 'org'), isNull);
    // Scopes still respect roles after the rotation.
    expect(tenant.ring.scopesAt(2), {'org', 'tenant:${t1.tenantId}'});
    expect(care.ring.scopesAt(2), isNot(contains('vault')));
  });

  test('removal is refused without the admin\'s own published key, and nothing changes', () async {
    for (final p in [mgr, vault, care, tenant]) {
      await p.service.publishMyKey();
    }
    owner.ring.put(1, 'org', KeyRing.randomKey());
    await expectLater(owner.service.removeMember('mgr-uid'), throwsStateError);
    expect(server.epoch, 1);
    expect(owner.ring.latestEpoch, 1);
    expect(server.members['mgr-uid']!.status, 'active');
  });

  test('a removal the server refuses leaves the old keys in place', () async {
    final failing = Phone(server, 'owner-uid', transport: FailingRemoval(server, 'owner-uid'), database: owner.db);
    await everyonePublishes();
    await failing.service.publishMyKey();
    await failing.service.grantAll();
    expect(failing.ring.latestEpoch, 1);
    await expectLater(failing.service.removeMember('mgr-uid'), throwsStateError);
    expect(failing.ring.latestEpoch, 1);
    expect(server.epoch, 1);
  });

  test('the owner cannot be removed, and nobody can remove themselves', () async {
    await everyonePublishes();
    await owner.service.grantAll();
    await expectLater(owner.service.removeMember('owner-uid'), throwsStateError);
    server.members['admin-uid'] = const RosterEntry(uid: 'admin-uid', role: Role.admin, status: 'active');
    final admin = Phone(server, 'admin-uid');
    addTearDown(admin.db.close);
    await admin.service.publishMyKey();
    await owner.service.grantAll();
    await admin.service.refreshMyKeys();
    await expectLater(admin.service.removeMember('owner-uid'), throwsStateError);
    await expectLater(admin.service.removeMember('admin-uid'), throwsStateError);
  });

  test('end to end: keys handed out, then records flow to the manager', () async {
    await everyonePublishes();
    await owner.service.grantAll();
    await mgr.service.refreshMyKeys();

    final relay = InMemoryRelay();
    SyncEngine engine(Phone p, String device) => SyncEngine(
          db: p.db,
          relay: relay,
          ring: p.ring,
          me: SyncIdentity(orgId: 'org', uid: p.uid, deviceId: device),
          cursors: MemoryKeyValueStore(),
        );
    final fromOwner = await engine(owner, 'device-1').syncOnce();
    expect(fromOwner.pushed, greaterThan(0));
    final atManager = await engine(mgr, 'dev-m').syncOnce();
    expect(atManager.applied, fromOwner.pushed);
    expect((await mgr.db.customSelect('SELECT COUNT(*) AS c FROM tenants').getSingle()).read<int>('c'), 1);
  });
}
