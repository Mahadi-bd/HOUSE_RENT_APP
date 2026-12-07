import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/data/sync/invite_code.dart';
import 'package:rent_solution/data/sync/key_transport.dart';

/// Where invitations live. The server checks the same rules as the in-memory version.
abstract interface class InviteTransport {
  /// Owner/Admin: stores an invitation and returns its id.
  Future<String> createInvite({
    required String email,
    required Role role,
    required bool vaultAccess,
    required Set<String> propertyScope,
    required String codeHash,
    String? linkedTenantId,
    Duration validFor = const Duration(days: 6),
  });

  /// The invited person joins: the invitation becomes accepted and the membership and roster entry are created together.
  Future<void> acceptInvite(InviteCode code, {required String email});
}

class _Invite {
  _Invite(this.email, this.role, this.vault, this.scope, this.hash, this.tenant, this.expires);

  final String email;
  final Role role;
  final bool vault;
  final List<String> scope;
  final String hash;
  final String? tenant;
  final DateTime expires;
  bool accepted = false;
}

/// Invitations in memory (tests, demo mode). Follows the same checks as the server rules.
class InMemoryInviteTransport implements InviteTransport {
  /// Creates a transport for member [uid].
  InMemoryInviteTransport(this.server, this.uid, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  /// Shared server state.
  final InMemoryKeyServer server;

  /// Acting member.
  final String uid;
  final DateTime Function() _clock;
  static final Map<InMemoryKeyServer, Map<String, _Invite>> _all = {};
  static int _next = 0;

  Map<String, _Invite> get _invites => _all.putIfAbsent(server, () => {});

  @override
  Future<String> createInvite({
    required String email,
    required Role role,
    required bool vaultAccess,
    required Set<String> propertyScope,
    required String codeHash,
    String? linkedTenantId,
    Duration validFor = const Duration(days: 6),
  }) async {
    final me = server.members[uid];
    if (me == null || !me.active || !me.isAdmin) {
      throw StateError('Only an Owner or Admin can invite.');
    }
    if (role == Role.owner || (role == Role.admin && me.role != Role.owner)) {
      throw StateError('This role cannot be invited by you.');
    }
    if (role == Role.tenant && (linkedTenantId == null || linkedTenantId.isEmpty)) {
      throw StateError('A tenant invitation must name the tenant record.');
    }
    final id = 'inv${_next++}';
    _invites[id] = _Invite(email.toLowerCase(), role, vaultAccess, propertyScope.toList()..sort(), codeHash, linkedTenantId, _clock().add(validFor));
    return id;
  }

  @override
  Future<void> acceptInvite(InviteCode code, {required String email}) async {
    final inv = _invites[code.inviteId];
    if (inv == null || inv.accepted) {
      throw StateError('This invitation is not valid any more.');
    }
    if (inv.email != email.toLowerCase()) {
      throw StateError('This invitation is for another email address.');
    }
    if (_clock().isAfter(inv.expires)) {
      throw StateError('This invitation has expired.');
    }
    if (inv.hash != code.secretHash ||
        inv.role != code.role ||
        inv.vault != code.vaultAccess ||
        inv.tenant != code.linkedTenantId ||
        inv.scope.join(',') != code.propertyScope.join(',')) {
      throw StateError('The invitation does not match.');
    }
    if (server.members.containsKey(uid)) {
      throw StateError('You are already a member.');
    }
    inv.accepted = true;
    server.members[uid] = RosterEntry(
      uid: uid,
      role: inv.role,
      status: 'active',
      vaultAccess: inv.vault,
      propertyScope: inv.scope.toSet(),
      linkedTenantId: inv.tenant,
      label: email.toLowerCase(),
    );
  }
}

/// Invitations in Firestore.
class FirestoreInviteTransport implements InviteTransport {
  /// Creates the transport.
  FirestoreInviteTransport({required this.orgId, required this.uid, FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  /// Organization.
  final String orgId;

  /// Acting member.
  final String uid;
  final FirebaseFirestore _db;

  @override
  Future<String> createInvite({
    required String email,
    required Role role,
    required bool vaultAccess,
    required Set<String> propertyScope,
    required String codeHash,
    String? linkedTenantId,
    Duration validFor = const Duration(days: 6),
  }) async {
    final ref = _db.collection('orgs/$orgId/invites').doc();
    await ref.set({
      'email': email.trim().toLowerCase(),
      'role': role.name,
      'codeHash': codeHash,
      'vaultAccess': vaultAccess,
      'status': 'pending',
      'createdBy': uid,
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(DateTime.now().toUtc().add(validFor)),
      if (propertyScope.isNotEmpty) 'propertyScope': (propertyScope.toList()..sort()),
      if (linkedTenantId != null) 'linkedTenantId': linkedTenantId,
    });
    return ref.id;
  }

  @override
  Future<void> acceptInvite(InviteCode code, {required String email}) async {
    final scope = code.propertyScope;
    final batch = _db.batch()
      ..update(_db.doc('orgs/${code.orgId}/invites/${code.inviteId}'), {'status': 'accepted', 'acceptedBy': uid})
      ..set(_db.doc('orgs/${code.orgId}/members/$uid'), {
        'role': code.role.name,
        'status': 'active',
        'vaultAccess': code.vaultAccess,
        'inviteId': code.inviteId,
        'codeHash': code.secretHash,
        'createdAt': FieldValue.serverTimestamp(),
        if (scope.isNotEmpty) 'propertyScope': scope,
        if (code.linkedTenantId != null) 'linkedTenantId': code.linkedTenantId,
      })
      ..set(_db.doc('orgs/${code.orgId}/directory/$uid'), {
        'role': code.role.name,
        'status': 'active',
        'vaultAccess': code.vaultAccess,
        'propertyScope': scope,
        if (code.linkedTenantId != null) 'linkedTenantId': code.linkedTenantId,
        'label': email.toLowerCase(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    await batch.commit();
  }
}

/// Owner/Admin side: creates an invitation and the one-line code to send.
Future<InviteCode> createInviteCode({
  required InviteTransport transport,
  required String orgId,
  required String orgName,
  required String email,
  required Role role,
  bool vaultAccess = false,
  Set<String> propertyScope = const {},
  String? linkedTenantId,
}) async {
  final secret = InviteCode.newSecret();
  final probe = InviteCode(
    orgId: orgId,
    inviteId: 'pending',
    secret: secret,
    role: role,
    vaultAccess: vaultAccess,
    orgName: orgName,
    propertyScope: propertyScope,
    linkedTenantId: linkedTenantId,
  );
  final id = await transport.createInvite(
    email: email,
    role: role,
    vaultAccess: vaultAccess,
    propertyScope: propertyScope,
    codeHash: probe.secretHash,
    linkedTenantId: linkedTenantId,
  );
  return InviteCode(
    orgId: orgId,
    inviteId: id,
    secret: secret,
    role: role,
    vaultAccess: vaultAccess,
    orgName: orgName,
    propertyScope: propertyScope,
    linkedTenantId: linkedTenantId,
  );
}
