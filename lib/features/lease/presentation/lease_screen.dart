import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/core/security/offline_lease.dart';
import 'package:rent_solution/features/auth/data/auth_repository.dart';
import 'package:rent_solution/features/lease/application/lease_provider.dart';
import 'package:rent_solution/features/organization/data/organization_repository.dart';
import 'package:rent_solution/features/sync/application/sync_controller.dart';

/// Shown when this phone must check in with the server before it can be used again.
class LeaseScreen extends ConsumerWidget {
  /// Creates the screen.
  const LeaseScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final verdict = ref.watch(leaseVerdictProvider).value ?? LeaseVerdict.expired;
    final sync = ref.watch(syncControllerProvider);
    final role = ref.watch(memberAccessProvider).value?.role;
    final days = role == null ? 7 : (OfflineLease.allowedFor(role)?.inDays ?? 7);
    String body;
    switch (verdict) {
      case LeaseVerdict.removed:
        body = t.leaseRemoved;
      case LeaseVerdict.clockTampered:
        body = t.leaseClock;
      case LeaseVerdict.expired:
      case LeaseVerdict.ok:
        body = t.leaseBody('$days');
    }
    return Scaffold(
      appBar: AppBar(title: Text(t.leaseTitle), automaticallyImplyLeading: false),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Icon(Icons.lock_clock_outlined, size: 64),
            const SizedBox(height: 16),
            Text(body),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: sync.running
                  ? null
                  : () async {
                      await ref.read(syncControllerProvider.notifier).syncNow();
                      ref.invalidate(leaseVerdictProvider);
                    },
              child: Text(sync.running ? t.syncRunning : t.leaseButton),
            ),
            if (sync.error != null || (sync.report?.offline ?? false)) ...[
              const SizedBox(height: 12),
              Text(t.leaseStillOffline, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            OutlinedButton(onPressed: () => ref.read(authRepositoryProvider).signOut(), child: Text(t.signOut)),
          ],
        ),
      ),
    );
  }
}
