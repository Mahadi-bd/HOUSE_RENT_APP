import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/open_database.dart';
import 'package:rent_solution/data/repositories/repository_providers.dart';
import 'package:rent_solution/data/sync/firestore_key_transport.dart';
import 'package:rent_solution/data/sync/invite_transport.dart';
import 'package:rent_solution/data/sync/key_service.dart';
import 'package:rent_solution/data/sync/key_transport.dart';
import 'package:rent_solution/features/sync/application/sync_controller.dart';

/// The key transport (Firestore) of the signed-in member.
final keyTransportProvider = FutureProvider<KeyTransport>((ref) async {
  final ctx = await ref.watch(writeContextProvider.future);
  return FirestoreKeyTransport(orgId: ctx.orgId, uid: ctx.userId);
});

/// The key service of the signed-in member.
final keyServiceProvider = FutureProvider<KeyService>((ref) async {
  final ctx = await ref.watch(writeContextProvider.future);
  return KeyService(
    orgId: ctx.orgId,
    uid: ctx.userId,
    transport: await ref.watch(keyTransportProvider.future),
    ring: ref.watch(keyRingProvider),
    store: const SecureKeyValueStore(),
    db: await ref.watch(appDatabaseProvider.future),
  );
});

/// Invitations (Firestore) of the signed-in member.
final inviteTransportProvider = FutureProvider<InviteTransport>((ref) async {
  final ctx = await ref.watch(writeContextProvider.future);
  return FirestoreInviteTransport(orgId: ctx.orgId, uid: ctx.userId);
});

/// The member list, read from the server.
final rosterProvider = FutureProvider.autoDispose<List<RosterEntry>>((ref) async {
  final transport = await ref.watch(keyTransportProvider.future);
  final entries = (await transport.roster()).values.toList()
    ..sort((a, b) => (a.label ?? a.uid).compareTo(b.label ?? b.uid));
  return entries;
});
