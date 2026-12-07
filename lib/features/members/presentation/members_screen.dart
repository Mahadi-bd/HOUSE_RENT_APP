import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rent_solution/core/localization/generated/app_localizations.dart';
import 'package:rent_solution/core/localization/role_labels.dart';
import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/utils/phone_utils.dart';
import 'package:rent_solution/data/local/open_database.dart';
import 'package:rent_solution/data/repositories/repository_providers.dart';
import 'package:rent_solution/data/sync/invite_code.dart';
import 'package:rent_solution/data/sync/invite_transport.dart';
import 'package:rent_solution/data/sync/key_transport.dart';
import 'package:rent_solution/features/organization/data/organization_repository.dart';
import 'package:rent_solution/features/sync/application/sync_providers.dart';
import 'package:url_launcher/url_launcher.dart';

class _Choice {
  const _Choice(this.id, this.name);

  final String id;
  final String name;
}

class _InviteInput {
  const _InviteInput({
    required this.email,
    required this.role,
    required this.vault,
    required this.scope,
    required this.tenantId,
  });

  final String email;
  final Role role;
  final bool vault;
  final Set<String> scope;
  final String? tenantId;
}

/// Owner/Admin: who is in the organization, invite someone, remove someone.
class MembersScreen extends ConsumerWidget {
  /// Creates the screen.
  const MembersScreen({super.key});

  Future<List<_Choice>> _choices(WidgetRef ref, String sql) async {
    final db = await ref.read(appDatabaseProvider.future);
    return [for (final r in await db.customSelect(sql).get()) _Choice(r.read<String>('id'), r.read<String>('name'))];
  }

  Future<void> _invite(BuildContext context, WidgetRef ref) async {
    final t = AppLocalizations.of(context);
    final myRole = ref.read(memberAccessProvider).value?.role;
    final properties = await _choices(ref, 'SELECT id, name FROM properties WHERE deleted_at IS NULL ORDER BY name');
    final tenants = await _choices(ref, 'SELECT id, name FROM tenants WHERE deleted_at IS NULL ORDER BY name');
    if (!context.mounted) {
      return;
    }
    final input = await showDialog<_InviteInput>(
      context: context,
      builder: (_) => _InviteDialog(properties: properties, tenants: tenants, canInviteAdmin: myRole == Role.owner),
    );
    if (input == null || !context.mounted) {
      return;
    }
    try {
      final ctx = await ref.read(writeContextProvider.future);
      final org = await ref.read(localOrganizationProvider.future);
      final code = await createInviteCode(
        transport: await ref.read(inviteTransportProvider.future),
        orgId: ctx.orgId,
        orgName: org?.name ?? '',
        email: input.email,
        role: input.role,
        vaultAccess: input.vault,
        propertyScope: input.scope,
        linkedTenantId: input.tenantId,
      );
      if (context.mounted) {
        await showDialog<void>(context: context, builder: (_) => _CodeDialog(code: code, email: input.email));
      }
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.membersFailed)));
      }
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, RosterEntry e) async {
    final t = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(t.memberRemoveTitle),
        content: Text('${e.label ?? e.uid}\n\n${t.memberRemoveWarn}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(t.memberRemove)),
        ],
      ),
    );
    if (sure != true || !context.mounted) {
      return;
    }
    try {
      final keys = await ref.read(keyServiceProvider.future);
      await keys.refreshMyKeys();
      await keys.removeMember(e.uid);
      ref.invalidate(rosterProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.memberRemovedMsg)));
      }
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.membersFailed)));
      }
    }
  }

  String _status(AppLocalizations t, String status) {
    switch (status) {
      case 'active':
        return t.statusActive;
      case 'suspended':
        return t.statusSuspended;
      default:
        return t.statusRemoved;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final roster = ref.watch(rosterProvider);
    final me = ref.watch(writeContextProvider).value?.userId;
    return Scaffold(
      appBar: AppBar(title: Text(t.membersTitle)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _invite(context, ref),
        icon: const Icon(Icons.person_add_alt_1_outlined),
        label: Text(t.inviteMember),
      ),
      body: roster.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(t.membersFailed))),
        data: (list) => list.isEmpty
            ? Center(child: Text(t.noMembers))
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                children: [
                  for (final e in list)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.person_outline),
                        title: Text('${e.label ?? e.uid}${e.uid == me ? ' ${t.youLabel}' : ''}'),
                        subtitle: Text('${roleLabel(t, e.role)} · ${_status(t, e.status)}'),
                        trailing: e.active && e.role != Role.owner && e.uid != me
                            ? TextButton(onPressed: () => _remove(context, ref, e), child: Text(t.memberRemove))
                            : null,
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _InviteDialog extends StatefulWidget {
  const _InviteDialog({required this.properties, required this.tenants, required this.canInviteAdmin});

  final List<_Choice> properties;
  final List<_Choice> tenants;
  final bool canInviteAdmin;

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _email = TextEditingController();
  final _role = ValueNotifier<Role>(Role.manager);
  final _vault = ValueNotifier<bool>(false);
  final _scope = ValueNotifier<Set<String>>({});
  final _tenant = ValueNotifier<String?>(null);
  final _error = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _email.dispose();
    _role.dispose();
    _vault.dispose();
    _scope.dispose();
    _tenant.dispose();
    _error.dispose();
    super.dispose();
  }

  void _submit() {
    final email = _email.text.trim();
    final ok = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email) &&
        (_role.value != Role.tenant || _tenant.value != null);
    if (!ok) {
      _error.value = true;
      return;
    }
    Navigator.pop(
      context,
      _InviteInput(
        email: email,
        role: _role.value,
        vault: _role.value != Role.tenant && _vault.value,
        scope: _role.value == Role.manager || _role.value == Role.caretaker ? _scope.value : <String>{},
        tenantId: _role.value == Role.tenant ? _tenant.value : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final roles = [Role.manager, Role.caretaker, Role.tenant, if (widget.canInviteAdmin) Role.admin];
    return AlertDialog(
      title: Text(t.inviteMember),
      content: SingleChildScrollView(
        child: ValueListenableBuilder<Role>(
          valueListenable: _role,
          builder: (context, role, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(labelText: t.inviteEmail),
              ),
              const SizedBox(height: 12),
              DropdownMenu<Role>(
                label: Text(t.inviteRole),
                initialSelection: role,
                expandedInsets: EdgeInsets.zero,
                dropdownMenuEntries: [for (final r in roles) DropdownMenuEntry(value: r, label: roleLabel(t, r))],
                onSelected: (v) {
                  if (v != null) {
                    _role.value = v;
                  }
                },
              ),
              if (role == Role.manager || role == Role.caretaker || role == Role.admin)
                ValueListenableBuilder<bool>(
                  valueListenable: _vault,
                  builder: (context, v, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: v,
                    onChanged: (x) => _vault.value = x,
                    title: Text(t.inviteVault),
                  ),
                ),
              if ((role == Role.manager || role == Role.caretaker) && widget.properties.isNotEmpty) ...[
                Text(t.inviteProperties, style: Theme.of(context).textTheme.bodySmall),
                ValueListenableBuilder<Set<String>>(
                  valueListenable: _scope,
                  builder: (context, picked, _) => Column(
                    children: [
                      for (final p in widget.properties)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: picked.contains(p.id),
                          title: Text(p.name),
                          onChanged: (x) => _scope.value = {
                            ...picked.where((id) => id != p.id),
                            if (x ?? false) p.id,
                          },
                        ),
                    ],
                  ),
                ),
              ],
              if (role == Role.tenant) ...[
                const SizedBox(height: 8),
                DropdownMenu<String>(
                  label: Text(t.inviteTenant),
                  expandedInsets: EdgeInsets.zero,
                  dropdownMenuEntries: [for (final x in widget.tenants) DropdownMenuEntry(value: x.id, label: x.name)],
                  onSelected: (v) => _tenant.value = v,
                ),
              ],
              ValueListenableBuilder<bool>(
                valueListenable: _error,
                builder: (context, show, _) => show
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(t.inviteCheck, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(onPressed: _submit, child: Text(t.inviteCreateButton)),
      ],
    );
  }
}

class _CodeDialog extends StatelessWidget {
  const _CodeDialog({required this.code, required this.email});

  final InviteCode code;
  final String email;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final text = t.inviteMessage(code.orgName, email, code.encode());
    return AlertDialog(
      title: Text(t.inviteCodeTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.inviteCodeHint),
            const SizedBox(height: 12),
            SelectableText(code.encode(), style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.inviteCopied)));
            }
          },
          child: Text(t.inviteCopy),
        ),
        TextButton(
          onPressed: () => launchUrl(whatsAppUri(null, text), mode: LaunchMode.externalApplication),
          child: Text(t.sendWhatsApp),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: Text(t.closeButton)),
      ],
    );
  }
}
