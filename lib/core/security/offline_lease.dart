import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';

/// What the offline check decided.
enum LeaseVerdict {
  /// The phone may be used.
  ok,

  /// Too long since the last check with the server.
  expired,

  /// The server refused this member (probably removed).
  removed,

  /// The phone clock was moved back.
  clockTampered,
}

/// How long a phone may be used without checking in with the server, per role. This limits what a
/// removed or stolen phone that is kept offline can do. Data is NOT erased: the phone is only locked
/// until it connects again.
abstract final class OfflineLease {
  /// The longest time without a server check, or null for no limit (the Owner).
  static Duration? allowedFor(Role role) {
    switch (role) {
      case Role.owner:
        return null;
      case Role.admin:
        return const Duration(days: 14);
      case Role.manager:
      case Role.caretaker:
        return const Duration(days: 7);
      case Role.tenant:
        return const Duration(days: 30);
    }
  }

  /// How much a phone clock may be behind the latest time it has seen before it counts as moved back.
  static const clockSlack = Duration(minutes: 15);

  /// The verdict for [role] at [now].
  static LeaseVerdict check({
    required Role role,
    required DateTime now,
    required DateTime? lastOk,
    required DateTime? latestSeen,
    required bool serverRefused,
  }) {
    final allowed = allowedFor(role);
    if (allowed == null) {
      return LeaseVerdict.ok;
    }
    if (serverRefused) {
      return LeaseVerdict.removed;
    }
    if (latestSeen != null && now.isBefore(latestSeen.subtract(clockSlack))) {
      return LeaseVerdict.clockTampered;
    }
    if (lastOk != null && now.difference(lastOk) > allowed) {
      return LeaseVerdict.expired;
    }
    return LeaseVerdict.ok;
  }
}

/// What this phone remembers about its last check with the server.
class LeaseRecord {
  /// Creates a record.
  const LeaseRecord({this.lastOk, this.latestSeen, this.serverRefused = false});

  /// Last time a sync with the server worked.
  final DateTime? lastOk;

  /// The latest clock time this phone has ever seen.
  final DateTime? latestSeen;

  /// The server refused this member at the last attempt.
  final bool serverRefused;
}

/// Keeps the lease record in secure storage.
class LeaseStore {
  /// Creates the store.
  const LeaseStore(this._store);

  final KeyValueStore _store;

  String _k(String name, String orgId) => 'lease_${name}_v1_$orgId';

  DateTime? _time(String? text) => text == null ? null : DateTime.tryParse(text)?.toUtc();

  /// Reads the record.
  Future<LeaseRecord> read(String orgId) async => LeaseRecord(
        lastOk: _time(await _store.read(_k('ok', orgId))),
        latestSeen: _time(await _store.read(_k('seen', orgId))),
        serverRefused: await _store.read(_k('denied', orgId)) == '1',
      );

  Future<void> _seen(String orgId, DateTime now) async {
    final seen = _time(await _store.read(_k('seen', orgId)));
    if (seen == null || now.isAfter(seen)) {
      await _store.write(_k('seen', orgId), now.toUtc().toIso8601String());
    }
  }

  /// Remembers the latest clock time (call whenever the app starts).
  Future<void> touch(String orgId, DateTime now) => _seen(orgId, now);

  /// A sync with the server worked.
  Future<void> markOk(String orgId, DateTime now) async {
    await _store.write(_k('ok', orgId), now.toUtc().toIso8601String());
    await _store.write(_k('denied', orgId), '0');
    await _seen(orgId, now);
  }

  /// The server refused this member.
  Future<void> markRefused(String orgId) => _store.write(_k('denied', orgId), '1');
}
