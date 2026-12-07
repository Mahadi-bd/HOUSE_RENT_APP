import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:rent_solution/core/permissions/role.dart';

/// Everything an invited person needs to join: it is sent to them (for example on WhatsApp) as one
/// line of text. The secret part proves they got it from the Owner; the rest must match the
/// invitation stored on the server, so changing the role in the text makes the server refuse it.
class InviteCode {
  /// Creates an invitation code.
  InviteCode({
    required this.orgId,
    required this.inviteId,
    required this.secret,
    required this.role,
    required this.vaultAccess,
    required this.orgName,
    Set<String> propertyScope = const {},
    this.linkedTenantId,
  }) : propertyScope = (propertyScope.toList()..sort());

  /// Organization.
  final String orgId;

  /// Invitation id on the server.
  final String inviteId;

  /// The secret the invited person must present.
  final String secret;

  /// Role they will get.
  final Role role;

  /// Approved for private data.
  final bool vaultAccess;

  /// Organization name (shown before joining).
  final String orgName;

  /// Properties (staff) in sorted order; empty = all.
  final List<String> propertyScope;

  /// The tenant record a tenant member is linked to.
  final String? linkedTenantId;

  static const _prefix = 'RS1.';

  /// SHA-256 of the secret (this is what the server stores).
  String get secretHash => sha256.convert(utf8.encode(secret)).toString();

  /// A fresh secret.
  static String newSecret() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(18, (_) => random.nextInt(256))).replaceAll('=', '');
  }

  /// One line of text.
  String encode() => _prefix +
      base64Url.encode(
        utf8.encode(
          jsonEncode({
            'o': orgId,
            'i': inviteId,
            's': secret,
            'r': role.name,
            'v': vaultAccess,
            'n': orgName,
            'p': propertyScope,
            if (linkedTenantId != null) 't': linkedTenantId,
          }),
        ),
      );

  /// Reads a code a person pasted (spaces and line breaks around it are ignored). Null if it is not a code.
  static InviteCode? tryParse(String text) {
    final start = text.indexOf(_prefix);
    if (start < 0) {
      return null;
    }
    final body = text.substring(start + _prefix.length).split(RegExp(r'\s')).first;
    try {
      final m = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(body)))) as Map<String, dynamic>;
      final role = Role.values.byName(m['r'] as String);
      if (role == Role.owner) {
        return null; // nobody can be invited as the owner
      }
      return InviteCode(
        orgId: m['o'] as String,
        inviteId: m['i'] as String,
        secret: m['s'] as String,
        role: role,
        vaultAccess: m['v'] as bool,
        orgName: m['n'] as String,
        propertyScope: {...(m['p'] as List<dynamic>).cast<String>()},
        linkedTenantId: m['t'] as String?,
      );
    } on Object {
      return null;
    }
  }
}
