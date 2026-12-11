import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rent_solution/core/permissions/permission_matrix.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/confirmation_service.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/local/enums.dart';
import 'package:rent_solution/data/repositories/payments_repository.dart';
import 'package:rent_solution/data/repositories/tenants_repository.dart';
import 'package:rent_solution/data/repositories/write_context.dart';
import 'package:rent_solution/data/sync/hlc.dart';
import 'package:rent_solution/data/sync/relay.dart';
import 'package:rent_solution/data/sync/relay_op.dart';
import 'package:rent_solution/data/sync/sender_policy.dart';
import 'package:rent_solution/data/sync/sync_engine.dart';

import 'helpers.dart';

/// One phone: its own database, its own keys, its own sync engine, all sharing one relay.
class Device {
  Device(this.uid, this.deviceId, this.relay, {SenderPolicy? policy})
      : db = memoryDb(),
        ring = KeyRing(),
        cursors = MemoryKeyValueStore() {
    engine = SyncEngine(
      db: db,
      relay: relay,
      ring: ring,
      me: SyncIdentity(orgId: 'org', uid: uid, deviceId: deviceId),
      cursors: cursors,
      policy: policy ?? const AllowAllSenders(),
    );
  }

  final String uid;
  final String deviceId;
  final InMemoryRelay relay;
  final AppDatabase db;
  final KeyRing ring;
  final MemoryKeyValueStore cursors;
  late final SyncEngine engine;

  Future<int> count(String table, {String where = '1 = 1'}) async =>
      (await db.customSelect('SELECT COUNT(*) AS c FROM $table WHERE $where').getSingle()).read<int>('c');

  Future<String?> text(String sql) async => (await db.customSelect(sql).getSingleOrNull())?.read<String?>('v');

  WriteContext ctx() => WriteContext(orgId: 'org', userId: uid, deviceId: deviceId);
}

/// The owner's phone makes the keys for everything that exists on it and hands out the right ones.
Future<void> shareKeys(Device owner, Map<Device, AccessProfile> others) async {
  final props = {for (final p in await owner.db.select(owner.db.properties).get()) p.id};
  final tenantProps = {
    for (final r in await owner.db.customSelect('SELECT t.id AS tid, u.property_id AS pid FROM tenants t JOIN units u ON u.id = t.unit_id').get())
      r.read<String>('tid'): r.read<String>('pid'),
  };
  final all = scopesFor(AccessProfile(uid: owner.uid, role: Role.owner), allProperties: props, tenantProperty: tenantProps);
  for (final scope in all) {
    if (owner.ring.keyFor(1, scope) == null) {
      owner.ring.put(1, scope, KeyRing.randomKey());
    }
  }
  others.forEach((device, profile) {
    device.ring.merge(owner.ring.restrictedTo(scopesFor(profile, allProperties: props, tenantProperty: tenantProps)));
  });
}

Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 8));

void main() {
  late InMemoryRelay relay;
  late Device a; // owner
  late Device b; // manager, all properties
  late ({String propertyId, String unitId, String tenantId}) t1;

  const mgr = AccessProfile(uid: 'mgr-uid', role: Role.manager);

  setUp(() async {
    relay = InMemoryRelay();
    a = Device('owner-uid', 'device-1', relay);
    b = Device('mgr-uid', 'dev-b', relay);
    t1 = await seedTenant(a.db);
    await paymentsFor(a.db, ownerAccess).record(tenantId: t1.tenantId, amount: 100000, method: PaymentMethod.cash);
    await chargesFor(a.db, ownerAccess).addCharge(tenantId: t1.tenantId, month: '2026-11', kind: ChargeKind.gas, amount: 50000);
    await expensesFor(a.db, ownerAccess).record(propertyId: t1.propertyId, category: ExpenseCategory.repair, amount: 10000, spentOn: DateTime.utc(2026, 11, 5, 6));
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
  });

  test('records reach another phone, newest clock first, parents before children', () async {
    await shareKeys(a, {b: mgr});
    final sentReport = await a.engine.syncOnce();
    expect(sentReport.pushed, greaterThanOrEqualTo(5));
    expect(await a.count('payments', where: "sync_status = 'pending'"), 0);

    final got = await b.engine.syncOnce();
    expect(got.applied, sentReport.pushed);
    expect(got.rejected, 0);
    expect(got.deferred, 0);
    for (final table in ['properties', 'units', 'tenants', 'payments', 'extra_charges', 'expenses']) {
      expect(await b.count(table), await a.count(table), reason: table);
    }
    expect(await b.text("SELECT name AS v FROM tenants"), 'Karim');
    expect(await b.count('payments', where: "sync_status = 'synced'"), 1);
  });

  test('syncing again changes nothing (no duplicates, own operations are not applied back)', () async {
    await shareKeys(a, {b: mgr});
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    final opsA = await a.count('sync_ops');
    final opsB = await b.count('sync_ops');
    final again = await a.engine.syncOnce();
    final againB = await b.engine.syncOnce();
    expect(again.prepared + again.pushed + again.pulled + again.applied, 0);
    expect(againB.prepared + againB.pushed + againB.pulled + againB.applied, 0);
    expect(await a.count('sync_ops'), opsA);
    expect(await b.count('sync_ops'), opsB);
    expect(await b.count('tenants'), 1);
  });

  test('the relay only holds ciphertext: no names, numbers or amounts are readable', () async {
    await vaultFor(a.db, ownerAccess).save(t1.tenantId, nidNo: '1234567890', permanentAddress: 'Secret Village');
    await shareKeys(a, {});
    await a.engine.syncOnce();
    final all = relay.stored.map((o) => '${o.ciphertext}${o.nonce}${o.entityId}').join();
    for (final secret in ['Karim', '1234567890', 'Secret', 'Rahim Villa', '01711111111']) {
      expect(all, isNot(contains(secret)), reason: secret);
    }
    expect(relay.stored.where((o) => o.scopeType == 'vault'), isNotEmpty);
  });

  test('the newest clock wins when two phones change the same record', () async {
    await shareKeys(a, {b: mgr});
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    await tenantsFor(a.db, ownerAccess).update(t1.tenantId, name: 'Owner Edit');
    await later();
    await TenantsRepository(b.db, guardFor(const MemberAccess(role: Role.manager)), b.ctx(), confirmations).update(t1.tenantId, name: 'Manager Edit');
    // Nobody has synced yet: both phones changed the same tenant.
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    await a.engine.syncOnce();
    expect(await a.text('SELECT name AS v FROM tenants'), 'Manager Edit');
    expect(await b.text('SELECT name AS v FROM tenants'), 'Manager Edit');
    expect(await a.count('tenants', where: "sync_status = 'pending'"), 0);
  });

  test('a cancelled payment (soft delete) reaches the other phone', () async {
    await shareKeys(a, {b: mgr});
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    final id = (await a.db.select(a.db.payments).getSingle()).id;
    await later();
    await paymentsFor(a.db, ownerAccess).voidPayment(id, reason: 'typo', confirmation: await confirmed(SensitiveAction.paymentVoid, id));
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    expect(await b.count('payments', where: 'deleted_at IS NOT NULL'), 1);
  });

  test('scoped staff and a tenant receive only what their keys allow', () async {
    final t2 = await seedTenant(a.db, unitNo: 'B1'); // a second property with its own tenant
    await paymentsFor(a.db, ownerAccess).record(tenantId: t2.tenantId, amount: 5000, method: PaymentMethod.cash);
    final c = Device('c-uid', 'dev-c', relay);
    final d = Device('d-uid', 'dev-d', relay);
    addTearDown(c.db.close);
    addTearDown(d.db.close);
    await shareKeys(a, {
      c: AccessProfile(uid: 'c-uid', role: Role.manager, propertyIds: {t1.propertyId}),
      d: AccessProfile(uid: 'd-uid', role: Role.tenant, linkedTenantId: t1.tenantId),
    });
    await a.engine.syncOnce();
    await c.engine.syncOnce();
    await d.engine.syncOnce();

    expect(await c.count('properties'), 1);
    expect(await c.count('tenants'), 1);
    expect(await c.count('payments'), 1);
    expect(await c.count('tenants', where: "id = '${t2.tenantId}'"), 0);

    expect(await d.count('tenants'), 1);
    expect(await d.count('payments'), 1);
    expect(await d.count('properties'), 0);
    expect(await d.count('expenses'), 0);
    expect(await d.count('tenants', where: "id = '${t2.tenantId}'"), 0);
  });

  test('private (vault) records only reach members with the vault key', () async {
    await vaultFor(a.db, ownerAccess).save(t1.tenantId, nidNo: '1234567890');
    await householdFor(a.db, ownerAccess).addMember(tenantId: t1.tenantId, type: HouseholdType.driver, name: 'Salam', idNo: 'AB123456');
    final v = Device('v-uid', 'dev-v', relay);
    addTearDown(v.db.close);
    await shareKeys(a, {
      b: mgr,
      v: const AccessProfile(uid: 'v-uid', role: Role.manager, vaultAccess: true),
    });
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    await v.engine.syncOnce();
    expect(await b.count('tenant_vaults'), 0);
    expect(await b.count('household_vaults'), 0);
    expect(await b.count('household_members'), 1); // basic household data is not private
    expect(await v.count('tenant_vaults'), 1);
    expect(await v.count('household_vaults'), 1);
    expect(await v.text('SELECT nid_no AS v FROM tenant_vaults'), '1234567890');
  });

  test('after a revoke and key rotation the removed member cannot read new data, the others can', () async {
    final c = Device('c-uid', 'dev-c', relay);
    addTearDown(c.db.close);
    const careProfile = AccessProfile(uid: 'c-uid', role: Role.caretaker);
    await shareKeys(a, {b: mgr, c: careProfile});
    await a.engine.syncOnce();
    await b.engine.syncOnce();
    await c.engine.syncOnce();

    // Owner revokes b: new epoch, only the remaining member gets the new keys.
    final props = {t1.propertyId};
    final rings = KeyHierarchy.rotate(admin: a.ring, remaining: [careProfile], allProperties: props, tenantProperty: {t1.tenantId: t1.propertyId});
    c.ring.merge(rings['c-uid']!);
    expect(a.ring.latestEpoch, 2);

    await later();
    await paymentsFor(a.db, ownerAccess).record(tenantId: t1.tenantId, amount: 7777, method: PaymentMethod.cash);
    await a.engine.syncOnce();
    final fromB = await b.engine.syncOnce();
    final fromC = await c.engine.syncOnce();

    expect(await b.count('payments'), 1, reason: 'the removed member never sees the new payment');
    expect(fromB.deferred, greaterThan(0));
    expect(await c.count('payments'), 2);
    expect(fromC.deferred, 0);
  });

  test('a changed ciphertext is refused and never applied', () async {
    await shareKeys(a, {b: mgr});
    await a.engine.syncOnce();
    final i = relay.stored.indexWhere((o) => o.entityType == 'payments');
    final op = relay.stored[i];
    final bytes = base64Decode(op.ciphertext);
    bytes[3] ^= 0x01;
    relay.replaceAt(i, op.withCiphertext(base64Encode(bytes)));
    final got = await b.engine.syncOnce();
    expect(got.rejected, 1);
    expect(await b.count('payments'), 0);
    expect(await b.count('tenants'), 1);
    expect(await b.text("SELECT reject_reason AS v FROM sync_ops WHERE state = 'rejected'"), 'changed or wrong key');
  });

  test('a caretaker may record payments but not change tenants (checked on the receiving phone)', () async {
    final k = Device('k-uid', 'dev-k', relay);
    addTearDown(k.db.close);
    const caretaker = MemberAccess(role: Role.caretaker);
    final policy = DirectorySenderPolicy({'owner-uid': ownerAccess, 'k-uid': caretaker});
    final receiver = Device('r-uid', 'dev-r', relay, policy: policy);
    addTearDown(receiver.db.close);
    await shareKeys(a, {
      k: const AccessProfile(uid: 'k-uid', role: Role.caretaker),
      receiver: const AccessProfile(uid: 'r-uid', role: Role.admin),
    });
    await a.engine.syncOnce();
    await k.engine.syncOnce();
    await receiver.engine.syncOnce();
    expect(await receiver.count('tenants'), 1);

    // The caretaker records a payment (allowed) and tampers with the tenant record (not allowed).
    await paymentsFor(k.db, caretaker).record(tenantId: t1.tenantId, amount: 3000, method: PaymentMethod.cash);
    await later();
    await k.db.customStatement("UPDATE tenants SET name = 'Hacked', hlc = ?, sync_status = 'pending'", [hlcNow('dev-k')]);
    await k.engine.syncOnce();
    final got = await receiver.engine.syncOnce();

    expect(await receiver.count('payments'), 2);
    expect(await receiver.text('SELECT name AS v FROM tenants'), 'Karim');
    expect(got.rejected, 1);
    expect(await receiver.text("SELECT reject_reason AS v FROM sync_ops WHERE state = 'rejected'"), 'sender not allowed');
  });

  test('a record that names another scope than it was sent in is refused; a far-future clock too', () async {
    final lite = Device('l-uid', 'dev-l', relay);
    addTearDown(lite.db.close);
    final ring = KeyRing.generate(1, {'tenant:t-mine', 'org'});
    lite.ring.merge(ring);

    Future<void> inject(String id, String table, Map<String, Object?> row, String scopeType, String scopeId, String hlc) async {
      final scopePath = scopeType == 'org' ? 'org' : '$scopeType:$scopeId';
      final box = await KeyHierarchy.encryptOp(ring, orgId: 'org', scope: scopePath, opId: id, senderUid: 'evil', plain: Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 't': table, 'row': row}))));
      await relay.push(RelayOp(
        id: id, senderUid: 'evil', deviceId: 'dev-evil', entityType: table, entityId: row['id']! as String, hlc: hlc,
        scopeType: scopeType, scopeId: scopeId, propertyId: scopeType == 'tenant' ? 'p9' : null, keyVersion: 1,
        nonce: box.nonce, ciphertext: box.ciphertext, createdAt: DateTime.now().toUtc(), expireAt: DateTime.now().toUtc().add(const Duration(days: 1)),
      ));
    }

    final h1 = hlcNow('dev-evil');
    await inject('x1', 'payments', {'id': 'pay-1', 'org_id': 'org', 'hlc': h1, 'tenant_id': 't-other'}, 'tenant', 't-mine', h1);
    final far = Hlc(DateTime.now().millisecondsSinceEpoch + Hlc.maxDriftMs + 120000, 0, 'dev-evil').pack();
    await inject('x2', 'org_profiles', {'id': 'prof-1', 'org_id': 'org', 'hlc': far}, 'org', 'org', far);

    final got = await lite.engine.syncOnce();
    expect(got.applied, 0);
    expect(got.rejected, 2);
    final reasons = [for (final r in await lite.db.customSelect("SELECT reject_reason AS v FROM sync_ops WHERE state = 'rejected' ORDER BY id").get()) r.read<String>('v')];
    expect(reasons, ['scope mismatch', 'clock too far ahead']);
  });

  test('offline: nothing is lost, the next round delivers', () async {
    await shareKeys(a, {b: mgr});
    relay.offline = true;
    final offline = await a.engine.syncOnce();
    expect(offline.offline, isTrue);
    expect(offline.pushed, 0);
    expect(await a.count('tenants', where: "sync_status = 'pending'"), 1);
    relay.offline = false;
    final online = await a.engine.syncOnce();
    expect(online.offline, isFalse);
    expect(online.pushed, greaterThanOrEqualTo(5));
    await b.engine.syncOnce();
    expect(await b.count('tenants'), 1);
  });

  test('a member without the key for a scope keeps that record local instead of sending it', () async {
    final w = Device('w-uid', 'dev-w', relay);
    addTearDown(w.db.close);
    w.ring.merge(KeyRing.generate(1, {'org'})); // no property or tenant keys
    await seedTenant(w.db);
    final report = await w.engine.syncOnce();
    expect(report.prepared, 0);
    expect(relay.stored, isEmpty);
    expect(await w.count('tenants', where: "sync_status = 'pending'"), 1);
  });

  test('an erasure record from another phone makes this phone erase the tenant too', () async {
    final lite = Device('l-uid', 'dev-l', relay);
    addTearDown(lite.db.close);
    final ring = KeyRing.generate(1, {'vault'});
    lite.ring.merge(ring);
    final erased = <String>[];
    final engine = SyncEngine(
      db: lite.db,
      relay: relay,
      ring: lite.ring,
      me: const SyncIdentity(orgId: 'org', uid: 'l-uid', deviceId: 'dev-l'),
      cursors: MemoryKeyValueStore(),
      onTenantErased: (id) async => erased.add(id),
    );
    final hlc = hlcNow('dev-owner');
    final row = {
      'id': 'er-1', 'org_id': 'org', 'created_at': 1, 'updated_at': 1, 'created_by': 'owner-uid', 'device_id': 'dev-owner',
      'hlc': hlc, 'tenant_id': 't-9', 'legal_record_id': 'lr-1', 'requested_by': 'owner-uid', 'erased_at': 5,
    };
    final box = await KeyHierarchy.encryptOp(ring, orgId: 'org', scope: 'vault', opId: 'er-op', senderUid: 'owner-uid',
        plain: Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 't': 'erasure_requests', 'row': row}))));
    await relay.push(RelayOp(
      id: 'er-op', senderUid: 'owner-uid', deviceId: 'dev-owner', entityType: 'erasure_requests', entityId: 'er-1', hlc: hlc,
      scopeType: 'vault', scopeId: 'org', keyVersion: 1, nonce: box.nonce, ciphertext: box.ciphertext,
      createdAt: DateTime.now().toUtc(), expireAt: DateTime.now().toUtc().add(const Duration(days: 1)),
    ));
    final report = await engine.syncOnce();
    expect(report.applied, 1);
    expect(erased, ['t-9']);
    expect(await lite.count('erasure_requests'), 1);
  });
}
