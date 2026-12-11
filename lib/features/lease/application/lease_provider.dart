import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/security/offline_lease.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/features/organization/data/organization_repository.dart';

/// The lease record store.
const leaseStore = LeaseStore(SecureKeyValueStore());

/// Whether this phone may be used, or must connect to the server first.
final leaseVerdictProvider = FutureProvider<LeaseVerdict>((ref) async {
  final access = ref.watch(memberAccessProvider).value;
  final org = ref.watch(localOrganizationProvider).value;
  if (access == null || org == null) {
    return LeaseVerdict.ok;
  }
  final now = DateTime.now().toUtc();
  final record = await leaseStore.read(org.id);
  if (record.lastOk == null) {
    await leaseStore.markOk(org.id, now); // the first start counts as a check
    return LeaseVerdict.ok;
  }
  final verdict = OfflineLease.check(
    role: access.role,
    now: now,
    lastOk: record.lastOk,
    latestSeen: record.latestSeen,
    serverRefused: record.serverRefused,
  );
  if (verdict == LeaseVerdict.ok) {
    await leaseStore.touch(org.id, now);
  }
  return verdict;
});
