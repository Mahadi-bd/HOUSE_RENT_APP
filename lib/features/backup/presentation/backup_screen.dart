import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/core/utils/formatters_context.dart';
import 'package:rent_solution/data/backup/backup_service.dart';
import 'package:rent_solution/features/backup/application/backup_controller.dart';

/// Make a password-protected backup file of everything on this phone.
class BackupScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  final _password = TextEditingController();
  final _again = TextEditingController();
  final _busy = ValueNotifier<bool>(false);
  final _message = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _password.dispose();
    _again.dispose();
    _busy.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final t = AppLocalizations.of(context);
    if (_password.text.length < 8) {
      _message.value = t.backupWeak;
      return;
    }
    if (_password.text != _again.text) {
      _message.value = t.backupMismatch;
      return;
    }
    _busy.value = true;
    _message.value = null;
    try {
      final info = await createBackup(ref, _password.text);
      if (mounted) {
        _message.value = t.backupDone('${info.rows}', '${info.files}');
        _password.clear();
        _again.clear();
      }
    } on Object {
      if (mounted) {
        _message.value = t.restoreFailed;
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final last = ref.watch(backupLastProvider).value;
    return Scaffold(
      appBar: AppBar(title: Text(t.backupTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(t.backupIntro),
            const SizedBox(height: 8),
            Text(last == null ? t.backupNever : t.backupLast(context.fmt.date(last)), style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 16),
            TextField(controller: _password, obscureText: true, decoration: InputDecoration(labelText: t.backupPassword)),
            const SizedBox(height: 12),
            TextField(controller: _again, obscureText: true, decoration: InputDecoration(labelText: t.backupPasswordAgain)),
            const SizedBox(height: 8),
            Text(t.backupPasswordWarn, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 16),
            ValueListenableBuilder<bool>(
              valueListenable: _busy,
              builder: (context, busy, _) => FilledButton(
                onPressed: busy ? null : _create,
                child: busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(t.backupCreate),
              ),
            ),
            ValueListenableBuilder<String?>(
              valueListenable: _message,
              builder: (context, text, _) => text == null
                  ? const SizedBox.shrink()
                  : Padding(padding: const EdgeInsets.only(top: 16), child: Text(text)),
            ),
          ],
        ),
      ),
    );
  }
}

/// A plain message for a restore error.
String restoreErrorText(AppLocalizations t, Object error) {
  if (error is BackupException) {
    switch (error.code) {
      case 'wrong_password':
        return t.restoreWrongPassword;
      case 'corrupt':
        return t.restoreCorrupt;
      case 'other_account':
        return t.restoreOtherAccount;
      case 'not_empty':
        return t.restoreNotEmpty;
      case 'unsupported':
        return t.restoreUnsupported;
    }
  }
  return t.restoreFailed;
}
