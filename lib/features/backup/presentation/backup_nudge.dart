import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/core/routing/route_names.dart';
import 'package:rent_solution/core/utils/formatters_context.dart';
import 'package:rent_solution/features/backup/application/backup_controller.dart';

/// Reminds the Owner/Admin to keep a recent backup.
class BackupNudge extends ConsumerWidget {
  /// Creates the card.
  const BackupNudge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final loaded = ref.watch(backupLastProvider);
    if (loaded.isLoading) {
      return const SizedBox.shrink();
    }
    final last = loaded.value;
    final old = last == null || DateTime.now().difference(last) > const Duration(days: 14);
    final text = last == null ? t.backupNever : (old ? t.backupOld(context.fmt.date(last)) : t.backupLast(context.fmt.date(last)));
    return Card(
      child: ListTile(
        leading: Icon(Icons.backup_outlined, color: old ? Theme.of(context).colorScheme.error : null),
        title: Text(t.backupOpen),
        subtitle: Text(text),
        onTap: () => context.push(RouteNames.backup),
      ),
    );
  }
}
