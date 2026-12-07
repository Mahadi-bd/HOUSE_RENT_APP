import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';

/// One line of the member roster (who is who, as published for every member to read).
class RosterEntry {
  /// Creates an entry.
  const RosterEntry({
    required this.uid,
    required this.role,
    required this.status,
    this.vaultAccess = false,
    this.propertyScope = const {},
    this.linkedTenantId,
    this.label,
  });

  /// Firebase uid.
  final String uid;

  /// A readable name for the member (their email), shown in the member list.
  final String? label;

  /// Role.
  final Role role;

  /// active, suspended or revoked.
  final String status;

  /// Approved for private data.
  final bool vaultAccess;

  /// Properties a manager or caretaker works with (empty = all).
  final Set<String> propertyScope;

  /// The tenant record of a tenant member.
  final String? linkedTenantId;

  /// True for a member who may use the app.
  bool get active => status == 'active';

  /// True for Owner and Admin.
  bool get isAdmin => role == Role.owner || role == Role.admin;

  /// The same member as a key-access profile.
  AccessProfile toProfile() => AccessProfile(
        uid: uid,
        role: role,
        propertyIds: propertyScope,
        linkedTenantId: linkedTenantId,
        vaultAccess: vaultAccess,
      );
}

/// A wrapped key bundle for one member at one key epoch.
class GrantEnvelope {
  /// Creates an envelope.
  const GrantEnvelope({required this.epoch, required this.bundle});

  /// Key epoch.
  final int epoch;

  /// The encoded [GrantBundle].
  final String bundle;
}

/// Where public keys, the roster and key bundles are kept (Firestore in the app).
abstract interface class KeyTransport {
  /// Owner only: creates the organization, the owner membership and the roster entry if missing.
  Future<void> ensureOrganization({required String name, String? label});

  /// Publishes this member's public key.
  Future<void> publishPublicKey(String publicKeyBase64);

  /// Admin: everyone's public keys (uid -> base64).
  Future<Map<String, String>> publicKeys();

  /// The roster of members.
  Future<Map<String, RosterEntry>> roster();

  /// Admin: stores key bundles for members.
  Future<void> putGrants(Map<String, GrantEnvelope> grants);

  /// This member's own bundle, if any.
  Future<GrantEnvelope?> myGrant();

  /// The organization's current key epoch.
  Future<int> currentEpoch();

  /// Admin: takes access away (status suspended or revoked) AND moves to [newEpoch] with the new
  /// bundles, all in ONE commit. The server refuses a removal without the new epoch.
  Future<void> removeMember({
    required RosterEntry member,
    required String newStatus,
    required int newEpoch,
    required Map<String, GrantEnvelope> grants,
  });
}

/// The server side of [InMemoryKeyTransport]: shared by several simulated phones.
class InMemoryKeyServer {
  /// Whether the organization exists.
  bool orgExists = false;

  /// Current key epoch.
  int epoch = 1;

  /// Roster by uid.
  final Map<String, RosterEntry> members = {};

  /// Public keys by uid.
  final Map<String, String> pubs = {};

  /// Key bundles by uid.
  final Map<String, GrantEnvelope> grants = {};
}

/// A key transport that lives in memory (tests and demo mode).
class InMemoryKeyTransport implements KeyTransport {
  /// Creates a transport for the member [uid].
  InMemoryKeyTransport(this.server, this.uid);

  /// The shared server state.
  final InMemoryKeyServer server;

  /// The member using this transport.
  final String uid;

  @override
  Future<void> ensureOrganization({required String name, String? label}) async {
    if (!server.orgExists) {
      server.orgExists = true;
      server.members[uid] = RosterEntry(uid: uid, role: Role.owner, status: 'active', vaultAccess: true, label: label);
    }
  }

  @override
  Future<void> publishPublicKey(String publicKeyBase64) async => server.pubs[uid] = publicKeyBase64;

  @override
  Future<Map<String, String>> publicKeys() async => Map.of(server.pubs);

  @override
  Future<Map<String, RosterEntry>> roster() async => Map.of(server.members);

  @override
  Future<void> putGrants(Map<String, GrantEnvelope> grants) async => server.grants.addAll(grants);

  @override
  Future<GrantEnvelope?> myGrant() async => server.grants[uid];

  @override
  Future<int> currentEpoch() async => server.epoch;

  @override
  Future<void> removeMember({
    required RosterEntry member,
    required String newStatus,
    required int newEpoch,
    required Map<String, GrantEnvelope> grants,
  }) async {
    if (newEpoch != server.epoch + 1 || !grants.containsKey(uid)) {
      throw StateError('The server needs the new key epoch and the admin bundle in the same commit.');
    }
    server.members[member.uid] = RosterEntry(
      uid: member.uid,
      role: member.role,
      status: newStatus,
      vaultAccess: member.vaultAccess,
      propertyScope: member.propertyScope,
      linkedTenantId: member.linkedTenantId,
      label: member.label,
    );
    server.epoch = newEpoch;
    server.grants.addAll(grants);
  }
}
