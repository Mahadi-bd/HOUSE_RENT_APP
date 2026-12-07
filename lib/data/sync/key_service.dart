import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:crypto/crypto.dart' as crypto;
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/sync/key_transport.dart';

/// Looks after this member's keys: the device key pair, the key ring, receiving key bundles, and,
/// for Owner and Admin, handing keys out and rotating them when someone is removed.
class KeyService {
  /// Creates the service. [ring] is shared with the sync engine.
  KeyService({
    required this.orgId,
    required this.uid,
    required this.transport,
    required this.ring,
    required this.store,
    required this.db,
  });

  /// Organization.
  final String orgId;

  /// This member.
  final String uid;

  /// Where keys and the roster live.
  final KeyTransport transport;

  /// The ring the sync engine uses.
  final KeyRing ring;

  /// Secure storage.
  final KeyValueStore store;

  /// Local database (to know which properties and tenants exist).
  final AppDatabase db;

  MemberKeyPair? _pair;

  String _fingerprint(String text) => crypto.sha256.convert(utf8.encode(text)).toString();

  /// Loads the saved key ring (call once at start).
  Future<void> loadRing() async {
    final saved = await store.read('key_ring_v1_$orgId');
    if (saved != null) {
      ring.merge(KeyRing.fromJson(jsonDecode(saved) as Map<String, dynamic>));
    }
  }

  Future<void> _saveRing() => store.write('key_ring_v1_$orgId', jsonEncode(ring.toJson()));

  /// This device's key pair (made once, kept in secure storage).
  Future<MemberKeyPair> ensureKeyPair() async {
    final existing = _pair;
    if (existing != null) {
      return existing;
    }
    final saved = await store.read('member_key_v1_$uid');
    if (saved != null) {
      final m = jsonDecode(saved) as Map<String, dynamic>;
      return _pair = MemberKeyPair.restore(
        privateBytes: base64Decode(m['p'] as String),
        publicBytes: base64Decode(m['u'] as String),
      );
    }
    final fresh = await MemberKeyPair.generate();
    await store.write(
      'member_key_v1_$uid',
      jsonEncode({'p': base64Encode(await fresh.privateBytes()), 'u': fresh.publicKeyBase64}),
    );
    return _pair = fresh;
  }

  /// Publishes this device's public key so an admin can wrap keys for it.
  Future<void> publishMyKey() async => transport.publishPublicKey((await ensureKeyPair()).publicKeyBase64);

  /// Fetches this member's key bundle and adds its keys to the ring. True when something new arrived.
  Future<bool> refreshMyKeys() async {
    final grant = await transport.myGrant();
    if (grant == null) {
      return false;
    }
    final fp = _fingerprint(grant.bundle);
    if (await store.read('grant_seen_v1_$orgId') == fp) {
      return false;
    }
    final opened = await KeyHierarchy.unwrap(
      GrantBundle.decode(grant.bundle),
      mine: await ensureKeyPair(),
      orgId: orgId,
      myUid: uid,
    );
    ring.merge(opened);
    await _saveRing();
    await store.write('grant_seen_v1_$orgId', fp);
    return true;
  }

  Future<({Set<String> properties, Map<String, String> tenants})> _scopes() async {
    final props = {for (final r in await db.customSelect('SELECT id FROM properties WHERE org_id = ?', variables: [Variable.withString(orgId)]).get()) r.read<String>('id')};
    final tenants = {
      for (final r in await db.customSelect(
        'SELECT t.id AS tid, u.property_id AS pid FROM tenants t JOIN units u ON u.id = t.unit_id WHERE t.org_id = ?',
        variables: [Variable.withString(orgId)],
      ).get())
        r.read<String>('tid'): r.read<String>('pid'),
    };
    return (properties: props, tenants: tenants);
  }

  Future<RosterEntry> _requireAdmin(Map<String, RosterEntry> roster) async {
    final me = roster[uid];
    if (me == null || !me.active || !me.isAdmin) {
      throw StateError('Only an Owner or Admin can hand out keys.');
    }
    return me;
  }

  /// Owner/Admin: makes keys for every property and tenant that exists here and gives each active
  /// member (who has published a key) the keys their role allows. Returns how many bundles were written.
  Future<int> grantAll() async {
    final roster = await transport.roster();
    await _requireAdmin(roster);
    final current = await transport.currentEpoch();
    if (ring.latestEpoch != 0 && ring.latestEpoch != current) {
      throw StateError('Fetch the newest keys first: another admin changed them.');
    }
    final pubs = await transport.publicKeys();
    final s = await _scopes();
    for (final scope in scopesFor(
      AccessProfile(uid: uid, role: roster[uid]!.role),
      allProperties: s.properties,
      tenantProperty: s.tenants,
    )) {
      if (ring.keyFor(current, scope) == null) {
        ring.put(current, scope, KeyRing.randomKey());
      }
    }
    await _saveRing();

    final grants = <String, GrantEnvelope>{};
    final fingerprints = <String, String>{};
    for (final e in roster.values.where((e) => e.active)) {
      final pub = pubs[e.uid];
      if (pub == null) {
        continue; // this person has not published a key yet
      }
      final sub = ring.restrictedTo(scopesFor(e.toProfile(), allProperties: s.properties, tenantProperty: s.tenants));
      final fp = _fingerprint(jsonEncode(sub.toJson()));
      if (await store.read('grant_fp_v1_${orgId}_${e.uid}') == fp) {
        continue;
      }
      final bundle = await KeyHierarchy.wrap(
        sub,
        recipient: SimplePublicKey(base64Decode(pub), type: KeyPairType.x25519),
        orgId: orgId,
        recipientUid: e.uid,
      );
      grants[e.uid] = GrantEnvelope(epoch: current, bundle: bundle.encode());
      fingerprints[e.uid] = fp;
    }
    if (grants.isEmpty) {
      return 0;
    }
    await transport.putGrants(grants);
    for (final f in fingerprints.entries) {
      await store.write('grant_fp_v1_${orgId}_${f.key}', f.value);
    }
    return grants.length;
  }

  /// Owner/Admin: removes [targetUid] (status [newStatus]) and moves everybody else to NEW keys, in one commit.
  /// The removed member keeps what they already had, but cannot read anything created from now on.
  Future<void> removeMember(String targetUid, {String newStatus = 'revoked'}) async {
    final roster = await transport.roster();
    await _requireAdmin(roster);
    final target = roster[targetUid];
    if (target == null || target.role.name == 'owner' || targetUid == uid) {
      throw StateError('This member cannot be removed.');
    }
    final current = await transport.currentEpoch();
    if (ring.latestEpoch != current) {
      throw StateError('Fetch the newest keys first: another admin changed them.');
    }
    final pubs = await transport.publicKeys();
    if (!pubs.containsKey(uid)) {
      throw StateError('Publish your own key first.');
    }
    final s = await _scopes();
    final remaining = [for (final e in roster.values) if (e.active && e.uid != targetUid) e.toProfile()];
    final perMember = KeyHierarchy.rotate(
      admin: ring,
      remaining: remaining,
      allProperties: s.properties,
      tenantProperty: s.tenants,
    );
    final newEpoch = ring.latestEpoch;
    final grants = <String, GrantEnvelope>{};
    final fingerprints = <String, String>{};
    for (final entry in perMember.entries) {
      final pub = pubs[entry.key];
      if (pub == null) {
        continue;
      }
      final bundle = await KeyHierarchy.wrap(
        entry.value,
        recipient: SimplePublicKey(base64Decode(pub), type: KeyPairType.x25519),
        orgId: orgId,
        recipientUid: entry.key,
      );
      grants[entry.key] = GrantEnvelope(epoch: newEpoch, bundle: bundle.encode());
      fingerprints[entry.key] = _fingerprint(jsonEncode(entry.value.toJson()));
    }
    try {
      await transport.removeMember(member: target, newStatus: newStatus, newEpoch: newEpoch, grants: grants);
    } on Object {
      ring.removeEpoch(newEpoch);
      rethrow;
    }
    await _saveRing();
    for (final f in fingerprints.entries) {
      await store.write('grant_fp_v1_${orgId}_${f.key}', f.value);
    }
  }
}
