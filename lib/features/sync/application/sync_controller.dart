import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/permissions/permission_matrix.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/core/utils/async_value_x.dart';
import 'package:rent_solution/data/local/enums.dart';
import 'package:rent_solution/data/local/open_database.dart';
import 'package:rent_solution/data/repositories/repository_providers.dart';
import 'package:rent_solution/data/sync/firestore_key_transport.dart';
import 'package:rent_solution/data/sync/firestore_relay.dart';
import 'package:rent_solution/data/sync/key_service.dart';
import 'package:rent_solution/data/sync/key_transport.dart';
import 'package:rent_solution/features/lease/application/lease_provider.dart';
import 'package:rent_solution/data/sync/sender_policy.dart';
import 'package:rent_solution/data/sync/sync_engine.dart';
import 'package:rent_solution/features/organization/data/organization_repository.dart';

/// What the sync card shows.
class SyncUiState {
  /// Creates the state.
  const SyncUiState({this.running = false, this.report, this.error, this.lastAt, this.stage});

  /// A sync is in progress.
  final bool running;

  /// The result of the last finished sync.
  final SyncReport? report;

  /// The error of the last sync (null when it worked).
  final Object? error;

  /// When the last sync finished.
  final DateTime? lastAt;

  /// The step a running (or failed) sync is at, so a stuck sync can be diagnosed.
  final String? stage;
}

/// The key ring of this member (filled from secure storage and from key bundles).
final keyRingProvider = Provider<KeyRing>((ref) => KeyRing());

/// Runs a full sync: keys first, then records.
class SyncController extends Notifier<SyncUiState> {
  @override
  SyncUiState build() => const SyncUiState();

  String _stage = 'start';

  void _at(String stage) {
    _stage = stage;
    state = SyncUiState(running: true, report: state.report, lastAt: state.lastAt, stage: stage);
  }

  /// Syncs now. Never throws; the result is in [state]. Gives up after 60 seconds.
  Future<void> syncNow() async {
    if (state.running) {
      return;
    }
    _stage = 'start';
    state = SyncUiState(running: true, report: state.report, lastAt: state.lastAt, stage: _stage);
    try {
      await _sync().timeout(const Duration(seconds: 60));
    } on Object catch (e) {
      state = SyncUiState(error: e, report: state.report, lastAt: state.lastAt, stage: _stage);
    }
  }

  Future<void> _sync() async {
    {
      if (Firebase.app().options.projectId.startsWith('placeholder')) {
        throw StateError('firebase_not_configured');
      }
      _at('local data');
      final ctx = await ref.read(writeContextProvider.future);
      final db = await ref.read(appDatabaseProvider.future);
      final org = await ref.read(localOrganizationProvider.future);
      final access = ref.read(memberAccessProvider).dataOrNull;
      final ring = ref.read(keyRingProvider);
      const store = SecureKeyValueStore();
      final transport = FirestoreKeyTransport(orgId: ctx.orgId, uid: ctx.userId);
      final keys = KeyService(orgId: ctx.orgId, uid: ctx.userId, transport: transport, ring: ring, store: store, db: db);

      _at('saved keys');
      await keys.loadRing();
      _at('organization on server');
      if (access?.role == Role.owner) {
        await transport.ensureOrganization(name: org?.name ?? 'My properties');
      }
      _at('publishing my key');
      await keys.publishMyKey();
      _at('fetching my keys');
      await keys.refreshMyKeys();
      _at('handing out keys');
      if (access?.role == Role.owner || access?.role == Role.admin) {
        await keys.grantAll();
      }

      _at('member list');
      final Map<String, RosterEntry> roster;
      try {
        roster = await transport.roster();
      } on Object catch (e) {
        // Only a member who is no longer active is refused the member list.
        if (e.toString().contains('permission-denied') && access?.role != Role.owner) {
          await leaseStore.markRefused(ctx.orgId);
          ref.invalidate(leaseVerdictProvider);
        }
        rethrow;
      }
      final policy = DirectorySenderPolicy({
        for (final e in roster.values.where((e) => e.active))
          e.uid: MemberAccess(
            role: e.role,
            vaultAccess: e.vaultAccess,
            grants: e.vaultAccess ? {Permission.tenantSensitiveRead, Permission.tenantSensitiveWrite} : const {},
            propertyScope: e.propertyScope,
            linkedTenantId: e.linkedTenantId,
          ),
      });
      final engine = SyncEngine(
        db: db,
        relay: FirestoreRelay(ctx.orgId),
        ring: ring,
        me: SyncIdentity(orgId: ctx.orgId, uid: ctx.userId, deviceId: ctx.deviceId),
        cursors: store,
        policy: policy,
        onTenantErased: (tenantId) async => (await ref.read(archiveRepositoryProvider.future))
            .eraseTenantPersonalData(tenantId, keepDocumentsOfType: const {DocumentType.legalNotice, DocumentType.noc}),
      );
      _at('sending and receiving records');
      final report = await engine.syncOnce();
      ref.read(dataRevisionProvider.notifier).bump();
      if (!report.offline) {
        await leaseStore.markOk(ctx.orgId, DateTime.now().toUtc());
        ref.invalidate(leaseVerdictProvider);
      }
      state = SyncUiState(report: report, lastAt: DateTime.now(), stage: _stage);
    }
  }
}

/// The sync controller.
final syncControllerProvider = NotifierProvider<SyncController, SyncUiState>(SyncController.new);

/// Runs one sync when the dashboard first opens (the person can also press the button).
final autoSyncProvider = FutureProvider<void>((ref) async {
  await Future<void>.delayed(const Duration(milliseconds: 300)); // never during the first screen build
  await ref.read(syncControllerProvider.notifier).syncNow();
});
