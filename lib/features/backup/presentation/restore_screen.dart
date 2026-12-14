import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/features/backup/application/backup_controller.dart';
import 'package:rent_solution/features/backup/presentation/backup_screen.dart';

/// On a new phone: choose the backup file, type its password, and get everything back.
class RestoreScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const RestoreScreen({super.key});

  @override
  ConsumerState<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends ConsumerState<RestoreScreen> {
  final _password = TextEditingController();
  final _path = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);
  final _message = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _password.dispose();
    _path.dispose();
    _busy.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final picked = await openFile(); // any file: the backup has its own extension
    _path.value = picked?.path;
  }

  Future<void> _restore() async {
    final t = AppLocalizations.of(context);
    final path = _path.value;
    if (path == null) {
      _message.value = t.restoreNoFile;
      return;
    }
    _busy.value = true;
    _message.value = null;
    try {
      await restoreBackup(ref, File(path), _password.text);
      if (mounted) {
        _message.value = t.restoreDone;
      }
    } on Object catch (e) {
      if (mounted) {
        _message.value = restoreErrorText(t, e);
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t.restoreTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(t.restoreHint),
            const SizedBox(height: 16),
            OutlinedButton.icon(onPressed: _pick, icon: const Icon(Icons.attach_file), label: Text(t.restorePick)),
            ValueListenableBuilder<String?>(
              valueListenable: _path,
              builder: (context, path, _) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(path == null ? t.restoreNoFile : path.split(RegExp(r'[\\/]')).last),
              ),
            ),
            TextField(controller: _password, obscureText: true, decoration: InputDecoration(labelText: t.backupPassword)),
            const SizedBox(height: 16),
            ValueListenableBuilder<bool>(
              valueListenable: _busy,
              builder: (context, busy, _) => FilledButton(
                onPressed: busy ? null : _restore,
                child: busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(t.restoreButton),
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
