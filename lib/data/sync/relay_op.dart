/// One encrypted operation as stored on the relay.
class RelayOp {
  /// Creates an operation.
  const RelayOp({
    required this.id,
    required this.senderUid,
    required this.deviceId,
    required this.entityType,
    required this.entityId,
    required this.hlc,
    required this.scopeType,
    required this.scopeId,
    required this.keyVersion,
    required this.nonce,
    required this.ciphertext,
    required this.createdAt,
    required this.expireAt,
    this.propertyId,
    this.order = 0,
  });

  /// Operation id (also the relay document id).
  final String id;

  /// Firebase uid of the sender.
  final String senderUid;

  /// Sending installation.
  final String deviceId;

  /// Table name of the record.
  final String entityType;

  /// Record id.
  final String entityId;

  /// Packed hybrid logical clock of the change.
  final String hlc;

  /// org, property, tenant or vault.
  final String scopeType;

  /// Scope id (the organization id for org and vault).
  final String scopeId;

  /// Property of a tenant-scoped record (relay routing only).
  final String? propertyId;

  /// Key epoch used.
  final int keyVersion;

  /// AES-GCM nonce (base64).
  final String nonce;

  /// Encrypted record (base64).
  final String ciphertext;

  /// Creation time.
  final DateTime createdAt;

  /// When the relay may delete it.
  final DateTime expireAt;

  /// Position given by the relay (increasing). Used as a pull cursor.
  final int order;

  /// A copy with the relay's position.
  RelayOp withOrder(int value) => RelayOp(
        id: id,
        senderUid: senderUid,
        deviceId: deviceId,
        entityType: entityType,
        entityId: entityId,
        hlc: hlc,
        scopeType: scopeType,
        scopeId: scopeId,
        propertyId: propertyId,
        keyVersion: keyVersion,
        nonce: nonce,
        ciphertext: ciphertext,
        createdAt: createdAt,
        expireAt: expireAt,
        order: value,
      );

  /// A copy with another ciphertext (tests).
  RelayOp withCiphertext(String value) => RelayOp(
        id: id,
        senderUid: senderUid,
        deviceId: deviceId,
        entityType: entityType,
        entityId: entityId,
        hlc: hlc,
        scopeType: scopeType,
        scopeId: scopeId,
        propertyId: propertyId,
        keyVersion: keyVersion,
        nonce: nonce,
        ciphertext: value,
        createdAt: createdAt,
        expireAt: expireAt,
        order: order,
      );
}
