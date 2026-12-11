import 'package:flutter_test/flutter_test.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/offline_lease.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';

void main() {
  final now = DateTime.utc(2026, 12, 20, 12);
  LeaseVerdict check(Role role, {Duration offline = Duration.zero, DateTime? seen, bool refused = false, bool noRecord = false}) =>
      OfflineLease.check(
        role: role,
        now: now,
        lastOk: noRecord ? null : now.subtract(offline),
        latestSeen: seen ?? now.subtract(offline),
        serverRefused: refused,
      );

  test('allowed time per role: owner none, admin 14, manager and caretaker 7, tenant 30 days', () {
    expect(OfflineLease.allowedFor(Role.owner), isNull);
    expect(OfflineLease.allowedFor(Role.admin), const Duration(days: 14));
    expect(OfflineLease.allowedFor(Role.manager), const Duration(days: 7));
    expect(OfflineLease.allowedFor(Role.caretaker), const Duration(days: 7));
    expect(OfflineLease.allowedFor(Role.tenant), const Duration(days: 30));
  });

  test('the phone is locked only after the allowed time has passed', () {
    expect(check(Role.manager, offline: const Duration(days: 7)), LeaseVerdict.ok);
    expect(check(Role.manager, offline: const Duration(days: 7, minutes: 1)), LeaseVerdict.expired);
    expect(check(Role.admin, offline: const Duration(days: 14, minutes: 1)), LeaseVerdict.expired);
    expect(check(Role.admin, offline: const Duration(days: 13)), LeaseVerdict.ok);
    expect(check(Role.tenant, offline: const Duration(days: 29)), LeaseVerdict.ok);
    expect(check(Role.tenant, offline: const Duration(days: 31)), LeaseVerdict.expired);
  });

  test('the owner is never locked, however long offline or refused', () {
    expect(check(Role.owner, offline: const Duration(days: 400), refused: true), LeaseVerdict.ok);
  });

  test('a member the server refused is locked at once', () {
    expect(check(Role.caretaker, refused: true), LeaseVerdict.removed);
  });

  test('a clock moved back is detected, small differences are not', () {
    expect(check(Role.manager, seen: now.add(const Duration(days: 3))), LeaseVerdict.clockTampered);
    expect(check(Role.manager, seen: now.add(const Duration(minutes: 10))), LeaseVerdict.ok);
    expect(check(Role.manager, seen: now.add(const Duration(minutes: 20))), LeaseVerdict.clockTampered);
  });

  test('a first start with no record is not locked', () {
    expect(check(Role.manager, noRecord: true), LeaseVerdict.ok);
  });

  group('LeaseStore', () {
    test('remembers the last good check and the latest clock time; a refusal is cleared by a good check', () async {
      final store = LeaseStore(MemoryKeyValueStore());
      expect((await store.read('org')).lastOk, isNull);
      await store.markOk('org', DateTime.utc(2026, 12, 1));
      await store.touch('org', DateTime.utc(2026, 12, 3));
      await store.touch('org', DateTime.utc(2026, 12, 2)); // an older time never replaces a newer one
      var r = await store.read('org');
      expect(r.lastOk, DateTime.utc(2026, 12, 1));
      expect(r.latestSeen, DateTime.utc(2026, 12, 3));
      expect(r.serverRefused, isFalse);
      await store.markRefused('org');
      expect((await store.read('org')).serverRefused, isTrue);
      await store.markOk('org', DateTime.utc(2026, 12, 4));
      r = await store.read('org');
      expect(r.serverRefused, isFalse);
      expect(r.latestSeen, DateTime.utc(2026, 12, 4));
    });

    test('each organization has its own record', () async {
      final store = LeaseStore(MemoryKeyValueStore());
      await store.markOk('a', DateTime.utc(2026, 12, 1));
      expect((await store.read('b')).lastOk, isNull);
    });
  });
}
