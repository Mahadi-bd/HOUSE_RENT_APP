import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/data/sync/key_transport.dart';

/// Public keys, the roster and key bundles in Firestore (rules: firebase/firestore.rules).
class FirestoreKeyTransport implements KeyTransport {
  /// Creates the transport for member [uid] of organization [orgId].
  FirestoreKeyTransport({required this.orgId, required this.uid, FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  /// Organization id.
  final String orgId;

  /// This member's Firebase uid.
  final String uid;

  final FirebaseFirestore _db;

  DocumentReference<Map<String, dynamic>> get _org => _db.doc('orgs/$orgId');
  DocumentReference<Map<String, dynamic>> _member(String id) => _db.doc('orgs/$orgId/members/$id');
  DocumentReference<Map<String, dynamic>> _directory(String id) => _db.doc('orgs/$orgId/directory/$id');
  DocumentReference<Map<String, dynamic>> _grant(String id) => _db.doc('orgs/$orgId/grants/$id');

  Map<String, dynamic> _mirror(RosterEntry e, String status) => {
        'role': e.role.name,
        'status': status,
        'vaultAccess': e.vaultAccess,
        'propertyScope': e.propertyScope.toList(),
        if (e.linkedTenantId != null) 'linkedTenantId': e.linkedTenantId,
        if (e.label != null && e.label!.isNotEmpty) 'label': e.label,
        'updatedAt': FieldValue.serverTimestamp(),
      };

  Map<String, dynamic> _grantData(String id, GrantEnvelope g) => {
        'recipientUid': id,
        'epoch': g.epoch,
        'bundle': g.bundle,
        'updatedAt': FieldValue.serverTimestamp(),
      };

  @override
  Future<void> ensureOrganization({required String name, String? label}) async {
    // A member may always read their own member document, even when it does not exist yet.
    if ((await _member(uid).get()).exists) {
      return;
    }
    final batch = _db.batch()
      ..set(_org, {'ownerUid': uid, 'name': name, 'keyVersion': 1, 'createdAt': FieldValue.serverTimestamp()})
      ..set(_member(uid), {
        'role': 'owner',
        'status': 'active',
        'vaultAccess': true,
        'createdAt': FieldValue.serverTimestamp(),
      })
      ..set(_directory(uid), {
        'role': 'owner',
        'status': 'active',
        'vaultAccess': true,
        if (label != null && label.isNotEmpty) 'label': label,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    await batch.commit();
  }

  @override
  Future<void> publishPublicKey(String publicKeyBase64) => _db
      .doc('orgs/$orgId/pubkeys/$uid')
      .set({'publicKey': publicKeyBase64, 'updatedAt': FieldValue.serverTimestamp()});

  @override
  Future<Map<String, String>> publicKeys() async {
    final snap = await _db.collection('orgs/$orgId/pubkeys').get();
    return {for (final d in snap.docs) d.id: d.data()['publicKey'] as String};
  }

  @override
  Future<Map<String, RosterEntry>> roster() async {
    final snap = await _db.collection('orgs/$orgId/directory').get();
    return {
      for (final d in snap.docs)
        d.id: RosterEntry(
          uid: d.id,
          role: Role.values.byName(d.data()['role'] as String),
          status: d.data()['status'] as String,
          vaultAccess: d.data()['vaultAccess'] as bool? ?? false,
          propertyScope: {...((d.data()['propertyScope'] as List<dynamic>?) ?? const []).cast<String>()},
          linkedTenantId: d.data()['linkedTenantId'] as String?,
          label: d.data()['label'] as String?,
        ),
    };
  }

  @override
  Future<void> putGrants(Map<String, GrantEnvelope> grants) async {
    final batch = _db.batch();
    grants.forEach((id, g) => batch.set(_grant(id), _grantData(id, g)));
    await batch.commit();
  }

  @override
  Future<GrantEnvelope?> myGrant() async {
    final d = await _grant(uid).get();
    final data = d.data();
    return data == null ? null : GrantEnvelope(epoch: data['epoch'] as int, bundle: data['bundle'] as String);
  }

  @override
  Future<int> currentEpoch() async => ((await _org.get()).data()?['keyVersion'] as int?) ?? 1;

  @override
  Future<void> removeMember({
    required RosterEntry member,
    required String newStatus,
    required int newEpoch,
    required Map<String, GrantEnvelope> grants,
  }) async {
    final batch = _db.batch()
      ..update(_member(member.uid), {'status': newStatus, 'updatedAt': FieldValue.serverTimestamp()})
      ..set(_directory(member.uid), _mirror(member, newStatus))
      ..update(_org, {'keyVersion': newEpoch});
    grants.forEach((id, g) => batch.set(_grant(id), _grantData(id, g)));
    await batch.commit();
  }
}
