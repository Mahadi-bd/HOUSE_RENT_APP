import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/friendly_error.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/features/sync/application/sync_controller.dart';

/// Sync status and the "Sync now" button.
class SyncCard extends ConsumerWidget {
  /// Creates the card.
  const SyncCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    ref.watch(autoSyncProvider); // one automatic sync when the dashboard opens
    final s = ref.watch(syncControllerProvider);
    final r = s.report;
    String line;
    if (s.running) {
      line = '${t.syncRunning} (${s.stage ?? ''})';
    } else if (s.error != null) {
      line = '${syncErrorText(t, s.error!)}\n(${s.stage ?? ''})';
    } else if (r == null) {
      line = t.syncNever;
    } else if (r.offline) {
      line = t.syncOffline;
    } else if (r.deferred > 0) {
      line = t.syncWaitingKeys('${r.deferred}');
    } else {
      line = t.syncResult('${r.pushed}', '${r.applied}');
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.syncTitle, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(line),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: s.running ? null : () => ref.read(syncControllerProvider.notifier).syncNow(),
              icon: const Icon(Icons.sync),
              label: Text(t.syncNow),
            ),
          ],
        ),
      ),
    );
  }
}

/// A plain message for a sync error.
String syncErrorText(AppLocalizations t, Object error) {
  final text = error.toString();
  if (text.contains('firebase_not_configured')) {
    return t.errorFirebaseNotReady;
  }
  if (text.contains('TimeoutException')) {
    return t.syncSlow;
  }
  if (text.contains('not-found') || text.contains('NOT_FOUND')) {
    return t.syncNoDatabase;
  }
  if (text.contains('failed-precondition') || text.contains('requires an index')) {
    return t.syncNoIndex;
  }
  if (text.contains('permission-denied')) {
    return t.syncNoPermission;
  }
  if (text.contains('unavailable') || text.contains('network')) {
    return t.syncOffline;
  }
  return t.syncFailed;
}
