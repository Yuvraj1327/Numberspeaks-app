import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/app_theme.dart';
import '../models/rm_exemption.dart';
import '../repositories/report_repository.dart';
import '../widgets/error_view.dart';
import '../widgets/loading_view.dart';
import '../widgets/ui_kit.dart';

/// "Exempted IDs": the users left out of the RM bonus and / or customer reports. Every exempted user is also hidden
/// from the RM Report. The backend is the authority; this screen reloads after every change.
class ExemptedIdsScreen extends StatefulWidget {
  const ExemptedIdsScreen({super.key});

  @override
  State<ExemptedIdsScreen> createState() => _ExemptedIdsScreenState();
}

class _ExemptedIdsScreenState extends State<ExemptedIdsScreen> {
  final TextEditingController _search = TextEditingController();
  List<Exemption> _entries = const [];
  List<ExemptionEvent> _history = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repo = context.read<ReportRepository>();
      final entries = await repo.getExemptions();
      final history = await repo.getExemptionHistory();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _history = history;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.userMessage;
        _loading = false;
      });
    }
  }

  /// Case and spaces are ignored (the app's username rule); similar IDs stay separate entries.
  static String _key(String s) => s.replaceAll(RegExp(r'\s+'), '').toUpperCase();

  bool _matches(String username) => _key(username).contains(_key(_search.text));

  Future<void> _run(Future<void> Function(ReportRepository repo) action, String done) async {
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    setState(() => _busy = true);
    try {
      await action(context.read<ReportRepository>());
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.userMessage)));
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          key: const Key('exemption-confirm'),
          scrollable: true,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('Cancel')),
            FilledButton(
                key: const Key('exemption-confirm-yes'),
                onPressed: () => Navigator.of(dialog).pop(true),
                child: const Text('Confirm')),
          ],
        ),
      ) ??
      false;

  Future<_Entry?> _ask({Exemption? existing}) => showDialog<_Entry>(
        context: context,
        builder: (_) => _ExemptionDialog(existing: existing),
      );

  Future<void> _add() async {
    final entry = await _ask();
    if (entry == null || !mounted) return;
    final ok = await _confirm('Exempt ${entry.username}?',
        '${entry.type!.label}: ${entry.type!.meaning}\n\nThe ID will no longer be shown in the RM Report. No data is deleted.');
    if (!ok || !mounted) return;
    await _run((repo) => repo.addExemption(entry.username, entry.type!, reason: entry.reason),
        '${entry.username} added to the exempted list.');
  }

  Future<void> _change(Exemption e) async {
    final entry = await _ask(existing: e);
    if (entry == null || entry.type == e.type || !mounted) return;
    final ok = await _confirm('Change the exemption of ${e.username}?', 'From ${e.type.label} to ${entry.type!.label}.');
    if (!ok || !mounted) return;
    await _run((repo) => repo.changeExemption(e.userId, entry.type!, reason: entry.reason),
        'Exemption of ${e.username} changed.');
  }

  Future<void> _remove(Exemption e) async {
    final entry = await showDialog<_Entry>(context: context, builder: (_) => _RemoveDialog(username: e.username));
    if (entry == null || !mounted) return;
    await _run((repo) => repo.removeExemption(e.userId, reason: entry.reason),
        '${e.username} removed from the exempted list.');
  }

  static String _when(String? iso) =>
      iso == null || iso.length < 16 ? '—' : iso.substring(0, 16).replaceAll('T', ' ');

  static const _muted = TextStyle(fontSize: 12.5, color: AppTheme.textMuted);

  Widget _entryCard(Exemption e) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: AppCard(
          key: Key('exemption-${e.userId}'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(e.username, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(e.type.label, key: Key('exemption-type-${e.userId}'), style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('Added ${_when(e.createdAt)}${e.updatedAt == e.createdAt ? '' : ' · changed ${_when(e.updatedAt)}'}',
                style: _muted),
            if (e.reason != null) Text('Reason: ${e.reason}', style: _muted),
            Wrap(alignment: WrapAlignment.end, children: [
              TextButton.icon(
                key: Key('exemption-change-${e.userId}'),
                onPressed: _busy ? null : () => _change(e),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Change'),
              ),
              TextButton.icon(
                key: Key('exemption-remove-${e.userId}'),
                onPressed: _busy ? null : () => _remove(e),
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Remove'),
              ),
            ]),
          ]),
        ),
      );

  Widget _historyLine(ExemptionEvent h) {
    final what = switch (h.action) {
      'added' => 'added as ${h.newType?.label}',
      'changed' => 'changed from ${h.oldType?.label} to ${h.newType?.label}',
      _ => 'removed (was ${h.oldType?.label})',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text('${_when(h.at)} · ${h.username} $what${h.reason == null ? '' : ' · ${h.reason}'}', style: _muted),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries.where((e) => _matches(e.username)).toList();
    final history = _history.where((h) => _matches(h.username)).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Exempted IDs')),
      body: _loading
          ? const LoadingView()
          : _error != null
              ? ErrorView(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  children: [
                    const Text('Exempted IDs are not shown in the RM Report. Their records are kept.', style: _muted),
                    const SizedBox(height: AppSpacing.sm),
                    FilledButton.icon(
                      key: const Key('exemption-add'),
                      onPressed: _busy ? null : _add,
                      icon: const Icon(Icons.person_off_outlined, size: 18),
                      label: const Text('Add exempted ID'),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    TextField(
                      key: const Key('exemption-search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Search ID', prefixIcon: Icon(Icons.search)),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    if (entries.isEmpty)
                      Text(_entries.isEmpty ? 'No ID is exempted.' : 'No exempted ID matches.', style: _muted),
                    for (final e in entries) _entryCard(e),
                    if (history.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.md),
                      const Text('History', style: TextStyle(fontWeight: FontWeight.w700)),
                      for (final h in history) _historyLine(h),
                    ],
                  ],
                ),
    );
  }
}

typedef _Entry = ({String username, ExemptionType? type, String? reason});

String? _reasonOf(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

/// Add (no [existing]) or change the type of one exempted ID.
class _ExemptionDialog extends StatefulWidget {
  final Exemption? existing;

  const _ExemptionDialog({this.existing});

  @override
  State<_ExemptionDialog> createState() => _ExemptionDialogState();
}

class _ExemptionDialogState extends State<_ExemptionDialog> {
  final TextEditingController _username = TextEditingController();
  final TextEditingController _reason = TextEditingController();
  late ExemptionType? _type = widget.existing?.type;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final username = widget.existing?.username ?? _username.text.trim();
    if (username.isEmpty || _type == null) {
      setState(() => _error = username.isEmpty ? 'Enter the user ID.' : 'Choose an exemption type.');
      return;
    }
    Navigator.of(context).pop((username: username, type: _type, reason: _reasonOf(_reason)));
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return AlertDialog(
      key: const Key('exemption-dialog'),
      scrollable: true,
      title: Text(existing == null ? 'Add exempted ID' : existing.username),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (existing == null) ...[
            TextField(
              key: const Key('exemption-username'),
              controller: _username,
              autofocus: true,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'User ID (exact)'),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Wrap(spacing: AppSpacing.xs, runSpacing: AppSpacing.xs, children: [
            for (final t in ExemptionType.values)
              ChoiceChip(
                key: Key('exemption-choice-${t.wire}'),
                label: Text(t.label),
                selected: _type == t,
                onSelected: (_) => setState(() {
                  _type = t;
                  _error = null;
                }),
              ),
          ]),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('exemption-reason'),
            controller: _reason,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Reason (optional)', counterText: ''),
          ),
          if (_error != null) Text(_error!, style: const TextStyle(color: AppTheme.danger, fontSize: 12.5)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('exemption-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// The confirmation of a removal, with its optional reason.
class _RemoveDialog extends StatefulWidget {
  final String username;

  const _RemoveDialog({required this.username});

  @override
  State<_RemoveDialog> createState() => _RemoveDialogState();
}

class _RemoveDialogState extends State<_RemoveDialog> {
  final TextEditingController _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('exemption-remove-dialog'),
      scrollable: true,
      title: Text('Remove ${widget.username}?'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('The ID is shown in the RM Report again and is eligible as before.'),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('exemption-reason'),
          controller: _reason,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'Reason (optional)', counterText: ''),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          key: const Key('exemption-remove-yes'),
          onPressed: () => Navigator.of(context)
              .pop((username: widget.username, type: null, reason: _reasonOf(_reason))),
          child: const Text('Remove'),
        ),
      ],
    );
  }
}
