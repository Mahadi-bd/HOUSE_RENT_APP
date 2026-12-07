import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/core/localization/role_labels.dart';
import 'package:rent_solution/features/organization/data/join_controller.dart';

/// An invited person pastes the code they received and joins the organization.
class JoinOrganizationScreen extends ConsumerStatefulWidget {
  /// Creates the screen.
  const JoinOrganizationScreen({super.key});

  @override
  ConsumerState<JoinOrganizationScreen> createState() => _JoinOrganizationScreenState();
}

class _JoinOrganizationScreenState extends ConsumerState<JoinOrganizationScreen> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  String _message(AppLocalizations t, Object error) {
    final text = error.toString();
    if (text.contains('invalid_code')) {
      return t.joinInvalid;
    }
    if (text.contains('permission-denied') || text.contains('StateError')) {
      return t.joinRefused;
    }
    return t.joinFailed;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final state = ref.watch(joinOrganizationControllerProvider);
    final controller = ref.read(joinOrganizationControllerProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: Text(t.joinTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(t.joinHint),
            const SizedBox(height: 16),
            TextField(
              controller: _code,
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(labelText: t.joinCodeLabel),
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _code,
              builder: (context, value, _) {
                final code = controller.preview(value.text);
                if (code == null) {
                  return const SizedBox.shrink();
                }
                return Card(
                  child: ListTile(
                    leading: const Icon(Icons.home_work_outlined),
                    title: Text(code.orgName),
                    subtitle: Text(t.joinPreview(roleLabel(t, code.role))),
                  ),
                );
              },
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: state.isLoading ? null : () => controller.join(_code.text),
              child: Text(t.joinButton),
            ),
            if (state.isLoading) ...[const SizedBox(height: 16), const Center(child: CircularProgressIndicator())],
            if (state.hasError) ...[
              const SizedBox(height: 16),
              Text(_message(t, state.error!), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}
