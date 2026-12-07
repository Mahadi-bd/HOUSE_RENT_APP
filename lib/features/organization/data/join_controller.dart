import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/security/local_secrets.dart';
import 'package:rent_solution/data/local/open_database.dart';
import 'package:rent_solution/data/sync/invite_code.dart';
import 'package:rent_solution/data/sync/invite_transport.dart';
import 'package:rent_solution/features/auth/data/auth_repository.dart';
import 'package:rent_solution/features/organization/data/organization_repository.dart';

/// Why a join failed (the screen turns this into a message).
class JoinFailure implements Exception {
  /// Creates the failure.
  const JoinFailure(this.code);

  /// invalid_code, not_signed_in, no_email.
  final String code;

  @override
  String toString() => 'JoinFailure($code)';
}

/// Joins an organization with an invitation code.
class JoinOrganizationController extends Notifier<AsyncValue<void>> {
  @override
  AsyncValue<void> build() => const AsyncData(null);

  /// Reads the code from [text] (null when it is not a code).
  InviteCode? preview(String text) => InviteCode.tryParse(text);

  /// Accepts the invitation on the server, then sets this phone up as that member.
  Future<void> join(String text) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() async {
      final code = InviteCode.tryParse(text);
      if (code == null) {
        throw const JoinFailure('invalid_code');
      }
      final user = ref.read(authRepositoryProvider).currentUser;
      if (user == null) {
        throw const JoinFailure('not_signed_in');
      }
      final email = user.email;
      if (email == null || email.isEmpty) {
        throw const JoinFailure('no_email');
      }
      await FirestoreInviteTransport(orgId: code.orgId, uid: user.uid).acceptInvite(code, email: email);
      final db = await ref.read(appDatabaseProvider.future);
      await OrganizationRepository(db, ref.read(localSecretsProvider)).joinOrganization(
        uid: user.uid,
        orgId: code.orgId,
        orgName: code.orgName,
        role: code.role,
        vaultAccess: code.vaultAccess,
        propertyScope: code.propertyScope.toSet(),
        linkedTenantId: code.linkedTenantId,
        displayName: user.displayName,
        email: email,
      );
    });
  }
}

/// The join controller.
final joinOrganizationControllerProvider =
    NotifierProvider<JoinOrganizationController, AsyncValue<void>>(JoinOrganizationController.new);
