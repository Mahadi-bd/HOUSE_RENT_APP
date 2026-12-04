import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rent_solution/data/sync/relay.dart';
import 'package:rent_solution/data/sync/relay_op.dart';

/// The real relay: Firebase Firestore (free Spark plan). It only ever sees encrypted operations.
/// The security rules (firebase/firestore.rules) decide who may reach which scope.
class FirestoreRelay implements RelayTransport {
  /// Creates the relay for [orgId].
  FirestoreRelay(this.orgId, {FirebaseFirestore? firestore}) : _db = firestore ?? FirebaseFirestore.instance;

  /// Organization id.
  final String orgId;

  final FirebaseFirestore _db;

  /// Re-read this much of the recent past on every pull, because server timestamps of operations
  /// committed at nearly the same time can arrive out of order. The engine skips known ones.
  static const _overlapMicros = 3000000;

  CollectionReference<Map<String, dynamic>> get _ops => _db.collection('orgs/$orgId/ops');

  @override
  Future<void> push(RelayOp op) async {
    final doc = _ops.doc(op.id);
    try {
      // The rules never allow editing: an operation that is already there was delivered earlier.
      if ((await doc.get()).exists) {
        return;
      }
      await doc.set({
        'senderUid': op.senderUid,
        'deviceId': op.deviceId,
        'entityType': op.entityType,
        'entityId': op.entityId,
        'hlc': op.hlc,
        'scopeType': op.scopeType,
        'scopeId': op.scopeId,
        if (op.propertyId != null) 'propertyId': op.propertyId,
        'keyVersion': op.keyVersion,
        'nonce': op.nonce,
        'ciphertext': op.ciphertext,
        'createdAt': FieldValue.serverTimestamp(),
        'expireAt': Timestamp.fromDate(op.expireAt),
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw RelayRejected(e.message);
      }
      rethrow;
    }
  }

  @override
  Future<List<RelayOp>> pull({
    required String scopeType,
    required String scopeId,
    required int afterOrder,
    int limit = 200,
  }) async {
    final from = Timestamp.fromMicrosecondsSinceEpoch(max(0, afterOrder - _overlapMicros));
    final snap = await _ops
        .where('scopeType', isEqualTo: scopeType)
        .where('scopeId', isEqualTo: scopeId)
        .where('createdAt', isGreaterThan: from)
        .orderBy('createdAt')
        .limit(limit)
        .get();
    return [
      for (final d in snap.docs)
        if (d.data()['createdAt'] is Timestamp)
          RelayOp(
            id: d.id,
            senderUid: d.data()['senderUid'] as String,
            deviceId: d.data()['deviceId'] as String,
            entityType: d.data()['entityType'] as String,
            entityId: d.data()['entityId'] as String,
            hlc: d.data()['hlc'] as String,
            scopeType: d.data()['scopeType'] as String,
            scopeId: d.data()['scopeId'] as String,
            propertyId: d.data()['propertyId'] as String?,
            keyVersion: d.data()['keyVersion'] as int,
            nonce: d.data()['nonce'] as String,
            ciphertext: d.data()['ciphertext'] as String,
            createdAt: (d.data()['createdAt'] as Timestamp).toDate().toUtc(),
            expireAt: (d.data()['expireAt'] as Timestamp).toDate().toUtc(),
            order: (d.data()['createdAt'] as Timestamp).microsecondsSinceEpoch,
          ),
    ];
  }
}
