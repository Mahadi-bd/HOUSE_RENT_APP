import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/local/enums.dart';
import 'package:rent_solution/data/sync/hlc.dart';
import 'package:rent_solution/data/sync/relay.dart';
import 'package:rent_solution/data/sync/relay_op.dart';
import 'package:rent_solution/data/sync/sender_policy.dart';
import 'package:rent_solution/data/sync/sync_scopes.dart';

/// Who this installation is.
class SyncIdentity {
  /// Creates the identity.
  const SyncIdentity({required this.orgId, required this.uid, required this.deviceId});

  /// Organization.
  final String orgId;

  /// Firebase uid of the signed-in member.
  final String uid;

  /// This installation.
  final String deviceId;
}

/// What one sync round did.
class SyncReport {
  /// Operations built from changed local records.
  int prepared = 0;

  /// Operations delivered to the relay.
  int pushed = 0;

  /// New operations fetched from the relay.
  int pulled = 0;

  /// Operations applied to the local database.
  int applied = 0;

  /// Operations refused (changed, not allowed, wrong scope, ...).
  int rejected = 0;

  /// Operations still waiting (for example for a key).
  int deferred = 0;

  /// True when the relay could not be reached (nothing is lost; the next round retries).
  bool offline = false;
}

enum _Outcome { applied, rejected, deferred }

/// Moves changes between devices through the relay: local changes out, remote changes in.
/// Records are sent as whole-row snapshots encrypted with the scope key; the newest clock wins.
class SyncEngine {
  /// Creates the engine. [ring] is the member's key ring (it may gain keys while the app runs).
  SyncEngine({
    required this.db,
    required this.relay,
    required this.ring,
    required this.me,
    required this.cursors,
    this.policy = const AllowAllSenders(),
    this.onTenantErased,
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  /// Local database.
  final AppDatabase db;

  /// The post-box.
  final RelayTransport relay;

  /// Keys this member holds.
  final KeyRing ring;

  /// This installation.
  final SyncIdentity me;

  /// Where the pull positions are kept.
  final KeyValueStore cursors;

  /// Who may write what.
  final SenderPolicy policy;

  /// Called when another phone erased a tenant's personal data on a legal notice, so this phone does
  /// the same (deleting rows never travels as a normal change).
  final Future<void> Function(String tenantId)? onTenantErased;

  final DateTime Function() _clock;

  /// One full round: build, send, fetch, apply. Never throws for a network problem.
  Future<SyncReport> syncOnce() async {
    final report = SyncReport();
    report.prepared = await prepareOutbox();
    try {
      report.pushed = await pushOutbox(report);
      report.pulled = await pullAll();
    } on Object catch (e) {
      if (e is RelayRejected) {
        rethrow;
      }
      report.offline = true;
    }
    await applyInbox(report);
    return report;
  }

  Future<bool> _opKnown(String opId) async =>
      (await (db.select(db.syncOps)..where((o) => o.id.equals(opId))).getSingleOrNull()) != null;

  /// Turns every locally changed record into an encrypted outgoing operation.
  Future<int> prepareOutbox() async {
    var count = 0;
    for (final table in syncTables) {
      final rows = await db.customSelect(
        "SELECT * FROM $table WHERE org_id = ? AND sync_status = 'pending'",
        variables: [Variable.withString(me.orgId)],
      ).get();
      for (final r in rows) {
        final row = Map<String, Object?>.from(r.data);
        final id = row['id']! as String;
        final hlc = row['hlc']! as String;
        final opId = '${me.deviceId}-$hlc-$table-$id';
        if (await _opKnown(opId)) {
          continue;
        }
        final scope = await resolveScope(db, table, row);
        if (scope == null) {
          continue;
        }
        final epoch = ring.latestEpoch;
        if (ring.keyFor(epoch, scope.path) == null) {
          continue; // this member holds no key for that scope: the record stays local
        }
        final box = await KeyHierarchy.encryptOp(
          ring,
          orgId: me.orgId,
          scope: scope.path,
          opId: opId,
          senderUid: me.uid,
          plain: Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 't': table, 'row': row}))),
        );
        final now = _clock();
        await db.into(db.syncOps).insert(
              SyncOpsCompanion.insert(
                id: opId,
                orgId: me.orgId,
                entityType: table,
                entityId: id,
                deviceId: me.deviceId,
                senderUid: me.uid,
                hlc: hlc,
                channel: scope.type == 'vault' ? SyncChannel.vault : SyncChannel.basic,
                scopeType: scope.type,
                scopeId: scope.id,
                propertyId: Value(scope.propertyId),
                direction: SyncDirection.outbox,
                keyVersion: box.epoch,
                nonce: box.nonce,
                ciphertext: box.ciphertext,
                createdAt: now,
                expireAt: now.add(const Duration(days: 29)),
              ),
            );
        count++;
      }
    }
    return count;
  }

  /// Sends waiting operations. Stops quietly when the relay cannot be reached.
  Future<int> pushOutbox(SyncReport report) async {
    final waiting = await (db.select(db.syncOps)
          ..where(
            (o) =>
                o.orgId.equals(me.orgId) &
                o.direction.equalsValue(SyncDirection.outbox) &
                o.state.equalsValue(SyncOpState.pending),
          )
          ..orderBy([(o) => OrderingTerm.asc(o.createdAt)]))
        .get();
    var sent = 0;
    for (final o in waiting) {
      try {
        await relay.push(
          RelayOp(
            id: o.id,
            senderUid: o.senderUid,
            deviceId: o.deviceId,
            entityType: o.entityType,
            entityId: o.entityId,
            hlc: o.hlc,
            scopeType: o.scopeType,
            scopeId: o.scopeId,
            propertyId: o.propertyId,
            keyVersion: o.keyVersion,
            nonce: o.nonce,
            ciphertext: o.ciphertext,
            createdAt: o.createdAt,
            expireAt: o.expireAt,
          ),
        );
      } on RelayRejected {
        // Built with an old key version or refused: forget it. The record is still marked
        // pending, so the next round builds a fresh operation with the newest keys.
        await (db.delete(db.syncOps)..where((x) => x.id.equals(o.id))).go();
        report.rejected++;
        continue;
      }
      final now = _clock();
      await (db.update(db.syncOps)..where((x) => x.id.equals(o.id))).write(
        SyncOpsCompanion(state: Value(SyncOpState.acknowledged), acknowledgedAt: Value(now)),
      );
      // Mark the record as delivered, but only if it was not changed again in the meantime.
      await db.customStatement(
        "UPDATE ${o.entityType} SET sync_status = 'synced' WHERE id = ? AND org_id = ? AND hlc = ?",
        [o.entityId, me.orgId, o.hlc],
      );
      sent++;
    }
    return sent;
  }

  Future<int> _cursor(String path) async => int.tryParse(await cursors.read('sync_cursor_v1_$path') ?? '') ?? 0;

  /// Fetches new operations of every scope this member holds a key for.
  Future<int> pullAll() async {
    var fresh = 0;
    for (final path in ring.allScopes) {
      final scope = SyncScope.fromPath(path, me.orgId);
      var after = await _cursor(path);
      while (true) {
        final before = after;
        final batch = await relay.pull(scopeType: scope.type, scopeId: scope.id, afterOrder: after);
        if (batch.isEmpty) {
          break;
        }
        for (final op in batch) {
          if (op.order > after) {
            after = op.order;
          }
          if (await _opKnown(op.id)) {
            continue; // our own operation coming back, or one we already have
          }
          await db.into(db.syncOps).insert(
                SyncOpsCompanion.insert(
                  id: op.id,
                  orgId: me.orgId,
                  entityType: op.entityType,
                  entityId: op.entityId,
                  deviceId: op.deviceId,
                  senderUid: op.senderUid,
                  hlc: op.hlc,
                  channel: op.scopeType == 'vault' ? SyncChannel.vault : SyncChannel.basic,
                  scopeType: op.scopeType,
                  scopeId: op.scopeId,
                  propertyId: Value(op.propertyId),
                  direction: SyncDirection.inbox,
                  keyVersion: op.keyVersion,
                  nonce: op.nonce,
                  ciphertext: op.ciphertext,
                  createdAt: op.createdAt,
                  expireAt: op.expireAt,
                ),
                mode: InsertMode.insertOrIgnore,
              );
          fresh++;
        }
        await cursors.write('sync_cursor_v1_$path', '$after');
        if (batch.length < 200 || after == before) {
          break; // last page, or no progress (the relay may repeat a few recent operations)
        }
      }
    }
    return fresh;
  }

  int _priority(String table) {
    final i = syncTables.indexOf(table);
    return i < 0 ? syncTables.length : i;
  }

  /// Applies waiting incoming operations. Operations that cannot be opened yet (no key) stay waiting.
  Future<void> applyInbox(SyncReport report) async {
    // Records of other scopes may point at rows this member never receives (a tenant sees no
    // property). Foreign keys are therefore not enforced while applying; the sender already
    // enforced them on its own database.
    await db.customStatement('PRAGMA foreign_keys = OFF');
    try {
      for (var pass = 0; pass < 3; pass++) {
        final waiting = await (db.select(db.syncOps)
              ..where(
                (o) =>
                    o.orgId.equals(me.orgId) &
                    o.direction.equalsValue(SyncDirection.inbox) &
                    o.state.equalsValue(SyncOpState.pending),
              ))
            .get()
          ..sort((a, b) {
            final byTable = _priority(a.entityType).compareTo(_priority(b.entityType));
            return byTable != 0 ? byTable : Hlc.parse(a.hlc).compareTo(Hlc.parse(b.hlc));
          });
        var progress = false;
        for (final op in waiting) {
          switch (await _applyOne(op)) {
            case _Outcome.applied:
              report.applied++;
              progress = true;
            case _Outcome.rejected:
              report.rejected++;
              progress = true;
            case _Outcome.deferred:
              break;
          }
        }
        if (!progress) {
          break;
        }
      }
    } finally {
      await db.customStatement('PRAGMA foreign_keys = ON');
    }
    report.deferred = (await (db.select(db.syncOps)
              ..where(
                (o) =>
                    o.orgId.equals(me.orgId) &
                    o.direction.equalsValue(SyncDirection.inbox) &
                    o.state.equalsValue(SyncOpState.pending),
              ))
            .get())
        .length;
  }

  Future<_Outcome> _reject(SyncOp op, String reason) async {
    await (db.update(db.syncOps)..where((x) => x.id.equals(op.id))).write(
      SyncOpsCompanion(state: Value(SyncOpState.rejected), rejectReason: Value(reason)),
    );
    return _Outcome.rejected;
  }

  Future<List<String>> _columnsOf(String table) async => [
        for (final r in await db.customSelect('SELECT name FROM pragma_table_info(\'$table\')').get())
          r.read<String>('name'),
      ];

  Future<_Outcome> _applyOne(SyncOp op) async {
    if (!syncTables.contains(op.entityType)) {
      return _reject(op, 'unknown record type');
    }
    final scopePath = SyncScope(op.scopeType, op.scopeId).path;
    Uint8List plain;
    try {
      plain = await KeyHierarchy.decryptOp(
        ring,
        orgId: me.orgId,
        scope: scopePath,
        epoch: op.keyVersion,
        opId: op.id,
        senderUid: op.senderUid,
        nonce: op.nonce,
        ciphertext: op.ciphertext,
      );
    } on StateError {
      return _Outcome.deferred; // no key yet: a later key grant may open it
    } on SecretBoxAuthenticationError {
      return _reject(op, 'changed or wrong key');
    } on FormatException {
      return _reject(op, 'damaged');
    }
    final Map<String, Object?> row;
    try {
      final body = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
      if (body['t'] != op.entityType) {
        return _reject(op, 'record type mismatch');
      }
      row = Map<String, Object?>.from(body['row'] as Map<String, dynamic>);
    } on Object {
      return _reject(op, 'damaged');
    }
    if (row['id'] != op.entityId || row['org_id'] != me.orgId || row['hlc'] != op.hlc) {
      return _reject(op, 'inconsistent record');
    }
    if (scopeTypeOf(op.entityType) != op.scopeType || scopeIdOfRow(op.entityType, row) != op.scopeId) {
      return _reject(op, 'scope mismatch');
    }
    final scope = SyncScope(op.scopeType, op.scopeId, propertyId: op.propertyId);
    if (!policy.mayWrite(op.senderUid, op.entityType, row, scope)) {
      return _reject(op, 'sender not allowed');
    }
    try {
      observeRemoteHlc(me.deviceId, Hlc.parse(op.hlc));
    } on HlcDriftException {
      return _reject(op, 'clock too far ahead');
    }

    try {
      final columns = await _columnsOf(op.entityType);
      await db.transaction(() async {
        final existing = await db.customSelect(
          'SELECT hlc FROM ${op.entityType} WHERE id = ? AND org_id = ?',
          variables: [Variable.withString(op.entityId), Variable.withString(me.orgId)],
        ).getSingleOrNull();
        if (existing != null && Hlc.parse(existing.read<String>('hlc')).compareTo(Hlc.parse(op.hlc)) >= 0) {
          return; // what we have is newer or the same: the newest clock wins
        }
        row['sync_status'] = SyncStatus.synced.name;
        final use = [for (final c in columns) if (row.containsKey(c)) c];
        final placeholders = List.filled(use.length, '?').join(', ');
        final updates = [for (final c in use) if (c != 'id') '$c = excluded.$c'].join(', ');
        await db.customStatement(
          'INSERT INTO ${op.entityType} (${use.join(', ')}) VALUES ($placeholders) '
          'ON CONFLICT(id) DO UPDATE SET $updates',
          [for (final c in use) row[c]],
        );
      });
    } on Object catch (e) {
      final text = e.toString().toUpperCase();
      return _reject(op, text.contains('UNIQUE') ? 'conflicts with local data' : 'database refused');
    }
    await (db.update(db.syncOps)..where((x) => x.id.equals(op.id))).write(
      SyncOpsCompanion(state: Value(SyncOpState.applied), appliedAt: Value(_clock())),
    );
    if (op.entityType == 'erasure_requests' && row['erased_at'] != null && row['tenant_id'] is String) {
      try {
        await onTenantErased?.call(row['tenant_id']! as String);
      } on Object {
        // The record is applied; a failed local erase is retried by the next erasure record or purge.
      }
    }
    return _Outcome.applied;
  }
}
