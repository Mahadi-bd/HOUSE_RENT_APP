import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/backup/backup_service.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/local/enums.dart';

import 'helpers.dart';

Future<int> _count(AppDatabase db, String sql) async =>
    (await db.customSelect('SELECT COUNT(*) AS c FROM $sql').getSingle()).read<int>('c');

void main() {
  late AppDatabase db;
  late Directory root;
  late Directory out;
  late MemoryKeyValueStore store;
  late ({String propertyId, String unitId, String tenantId}) t1;
  final scan = Uint8List.fromList(List.generate(500, (i) => i % 251));
  const password = 'correct horse 42';
  const fast = 1000; // few PBKDF2 rounds: these tests only check the logic

  setUp(() async {
    db = memoryDb();
    root = Directory.systemTemp.createTempSync('rent_solution_bk_root_');
    out = Directory.systemTemp.createTempSync('rent_solution_bk_out_');
    store = MemoryKeyValueStore();
    t1 = await seedTenant(db);
    await paymentsFor(db, ownerAccess).record(tenantId: t1.tenantId, amount: 250000, method: PaymentMethod.cash);
    await vaultFor(db, ownerAccess).save(t1.tenantId, nidNo: '1234567890', permanentAddress: 'Secret Village');
    await documentsFor(db, ownerAccess, root, keyStore: store)
        .store(tenantId: t1.tenantId, type: DocumentType.nid, bytes: scan, extension: 'jpg');
    await store.write('key_ring_v1_org', 'RING-JSON');
    await store.write('member_key_v1_owner-uid', 'MEMBER-KEY');
  });
  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
    out.deleteSync(recursive: true);
  });

  BackupService service(AppDatabase d, Directory r, KeyValueStore s, {String uid = 'owner-uid', String? org = 'org'}) =>
      BackupService(db: d, store: s, root: r, uid: uid, orgId: org);

  Future<File> makeBackup() async {
    final file = File('${out.path}/b.rsbk');
    await service(db, root, store).create(file, password: password, iterations: fast);
    return file;
  }

  Future<({AppDatabase db, Directory root, MemoryKeyValueStore store})> freshPhone() async {
    final d = memoryDb();
    final r = Directory.systemTemp.createTempSync('rent_solution_bk_new_');
    addTearDown(() async {
      await d.close();
      r.deleteSync(recursive: true);
    });
    return (db: d, root: r, store: MemoryKeyValueStore());
  }

  test('a backup restores everything on a new, empty phone: records, keys and documents', () async {
    final file = await makeBackup();
    final n = await freshPhone();
    final info = await service(n.db, n.root, n.store, org: null).restore(file, password: password);
    expect(info.files, 1);
    expect(info.orgId, 'org');
    for (final table in ['organizations', 'properties', 'units', 'tenants', 'payments', 'tenant_vaults', 'documents', 'audit_logs', 'memberships']) {
      expect(await _count(n.db, table), await _count(db, table), reason: table);
    }
    expect(await n.store.read('key_ring_v1_org'), 'RING-JSON');
    expect(await n.store.read('member_key_v1_owner-uid'), 'MEMBER-KEY');
    expect(await n.store.read('vault_key_v1'), await store.read('vault_key_v1'));
    // The restored vault key opens the restored document.
    final doc = await n.db.select(n.db.documents).getSingle();
    expect(await documentsFor(n.db, ownerAccess, n.root, keyStore: n.store).read(doc.id), scan);
    expect((await n.db.auditDao.verifyChain('org')).ok, isTrue);
    expect((await n.db.customSelect('SELECT nid_no AS v FROM tenant_vaults').getSingle()).read<String>('v'), '1234567890');
    expect(await n.db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('the backup file contains no readable data', () async {
    final text = String.fromCharCodes((await makeBackup()).readAsBytesSync());
    for (final secret in ['Karim', '1234567890', 'Secret Village', 'RING-JSON', 'MEMBER-KEY', 'Rahim Villa']) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });

  test('a wrong password is refused and nothing is written', () async {
    final file = await makeBackup();
    final n = await freshPhone();
    await expectLater(
      service(n.db, n.root, n.store, org: null).restore(file, password: 'wrong password'),
      throwsA(isA<BackupException>().having((e) => e.code, 'code', 'wrong_password')),
    );
    expect(await _count(n.db, 'organizations'), 0);
    expect(await n.store.read('vault_key_v1'), isNull);
    expect(n.root.listSync(), isEmpty);
  });

  test('a changed file is detected and nothing is written', () async {
    final file = await makeBackup();
    final bytes = file.readAsBytesSync();
    bytes[bytes.length - 40] ^= 0x01; // inside the last (document) record
    file.writeAsBytesSync(bytes);
    final n = await freshPhone();
    await expectLater(
      service(n.db, n.root, n.store, org: null).restore(file, password: password),
      throwsA(isA<BackupException>().having((e) => e.code, 'code', 'corrupt')),
    );
    expect(await _count(n.db, 'organizations'), 0);
    expect(n.root.listSync(), isEmpty);
    expect(await n.store.read('vault_key_v1'), isNull);
  });

  test('a cut-off file and a file that is not a backup are refused', () async {
    final bytes = (await makeBackup()).readAsBytesSync();
    final cut = File('${out.path}/cut.rsbk')..writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
    final junk = File('${out.path}/junk.rsbk')..writeAsBytesSync(List.filled(200, 7));
    for (final f in [cut, junk]) {
      final n = await freshPhone();
      await expectLater(service(n.db, n.root, n.store, org: null).restore(f, password: password), throwsA(isA<BackupException>()));
    }
  });

  test('another account cannot restore it, and a phone that already has an organization refuses', () async {
    final file = await makeBackup();
    final n = await freshPhone();
    await expectLater(
      service(n.db, n.root, n.store, uid: 'someone-else', org: null).restore(file, password: password),
      throwsA(isA<BackupException>().having((e) => e.code, 'code', 'other_account')),
    );
    await db.customStatement(
      "INSERT INTO organizations (id, org_id, created_at, updated_at, created_by, device_id, hlc, name, owner_uid) VALUES ('org','org',1,1,'u','d','h','N','u')",
    );
    await expectLater(
      service(db, root, store).restore(file, password: password),
      throwsA(isA<BackupException>().having((e) => e.code, 'code', 'not_empty')),
    );
  });

  test('a weak password is refused and no file is left behind', () async {
    final file = File('${out.path}/weak.rsbk');
    await expectLater(
      service(db, root, store).create(file, password: 'short', iterations: fast),
      throwsA(isA<BackupException>().having((e) => e.code, 'code', 'weak_password')),
    );
    expect(file.existsSync(), isFalse);
    expect(File('${file.path}.part').existsSync(), isFalse);
  });

  test('records that were not yet sent are still waiting to be sent after a restore', () async {
    final file = await makeBackup();
    final pending = await _count(db, "payments WHERE sync_status = 'pending'");
    expect(pending, greaterThan(0));
    final n = await freshPhone();
    await service(n.db, n.root, n.store, org: null).restore(file, password: password);
    expect(await _count(n.db, "payments WHERE sync_status = 'pending'"), pending);
  });
}
