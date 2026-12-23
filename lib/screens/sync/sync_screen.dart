import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show SyncException;

import '../../localization/app_localizations.dart';
import '../../localization/sync_strings.dart';
import '../../sync/sync_gate.dart';
import '../../sync/sync_service.dart';
import '../../utils/format_utils.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/access/sensitive_action_gate.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import '../../widgets/sync_widgets.dart';
import 'join_group_screen.dart';
import 'link_device_screen.dart';
import 'sync_diagnostics_screen.dart';

String platformLabel(AppLocalizations l, String p) =>
    p == 'windows' ? l.platformWindows : l.platformPhone;

/// Sync home (contract 12): status, last sync, "Sync now", pause, linked
/// devices, conflicts, log, Wi-Fi help, mobile data, privacy and rollback.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key, this.service});
  final SyncService? service;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  SyncService get _s => widget.service ?? SyncService.instance;
  List<SyncDevice> _devices = const [];
  List<Map<String, Object?>> _log = const [];
  String? _safety;
  bool _busy = false;
  SyncBlock? _startBlock;
  bool _mobileData = false;

  @override
  void initState() {
    super.initState();
    _s.status.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    _s.status.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (!_s.isLinked) {
      // A fresh install may not have received the server's flags yet.
      await _s.ensureFlags();
      final b = await _s.startBlock();
      if (mounted) {
        setState(() {
          _devices = const [];
          _startBlock = b;
        });
      }
      return;
    }
    final md = await _s.mobileDataAllowed();
    if (mounted) setState(() => _mobileData = md);
    final d = await _s.devices();
    final log = await _s.recentLog();
    final safety = await _s.safetyBackupPath();
    if (!mounted) return;
    setState(() {
      _devices = d;
      _log = log;
      _safety = safety;
    });
  }

  Future<void> _run(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
    } on SyncException catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          AppLocalizations.of(context).syncErrorText(e.code),
          severity: AppSnackBarSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Future<void> _start() async {
    final l = AppLocalizations.of(context);
    final ok = await SensitiveActionGate.confirmOrReauthenticate(
      context,
      title: l.syncStart,
      message: '${l.syncStartPhoneNote}\n\n${l.syncStartNote}\n\n${l.syncPrivacy}',
      confirmLabel: l.syncStart,
      cancelLabel: l.cancel,
      requireOwner: true,
    );
    if (!ok || !mounted) return;
    await _run(() async {
      final b = await _s.confirmLicenceForLinking();
      if (b != SyncBlock.none) throw SyncException(_s.blockIssue(b));
      await _s.found();
    });
    if (mounted && _s.isLinked) await _openLink();
  }

  Future<void> _openJoin() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => JoinGroupScreen(service: _s)),
  );

  /// Other devices of the group that are still linked.
  Iterable<SyncDevice> get _otherActive => _devices.where((d) => !d.me && !d.revoked);

  Future<void> _openLink() async {
    // One PC per group (contract caps): say so before the owner goes
    // through the steps.
    if (_otherActive.any((d) => d.platform == 'windows')) {
      AppSnackBar.show(context, AppLocalizations.of(context).syncErrorText('pc_already_linked'), severity: AppSnackBarSeverity.warning);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => LinkDeviceScreen(service: _s)),
    );
  }

  Future<void> _unlink(SyncDevice d) async {
    final l = AppLocalizations.of(context);
    final ok = await SensitiveActionGate.confirmOrReauthenticate(
      context,
      title: l.unlinkConfirmTitle(d.name),
      message: l.unlinkExplain,
      confirmLabel: l.unlinkDevice,
      cancelLabel: l.cancel,
      isDestructive: true,
      requireOwner: true,
    );
    if (ok) await _run(() => _s.unlink(d.id));
  }

  Future<void> _leave() async {
    final l = AppLocalizations.of(context);
    final ok = await SensitiveActionGate.confirmOrReauthenticate(
      context,
      title: l.leaveGroup,
      message: l.leaveExplain,
      confirmLabel: l.leaveGroup,
      cancelLabel: l.cancel,
      isDestructive: true,
      requireOwner: true,
    );
    if (ok) await _run(_s.leave);
  }

  Future<void> _rollback() async {
    final l = AppLocalizations.of(context);
    final ok = await SensitiveActionGate.confirmOrReauthenticate(
      context,
      title: l.rollbackTitle,
      message: l.rollbackExplain,
      confirmLabel: l.rollbackTitle,
      cancelLabel: l.cancel,
      isDestructive: true,
      requireOwner: true,
    );
    if (ok) await _run(_s.rollbackToSafetyBackup);
  }

  /// The block text; for a licence that was not confirmed, the reason the
  /// server check failed (offline, unreachable, invalid, legacy key)
  /// instead of a generic "connect to the internet".
  String _blockText(AppLocalizations l, SyncBlock b) {
    final why = _s.lastLicenceIssue;
    if (b == SyncBlock.licenceNeedsInternet && why != null) return l.syncErrorText(why);
    final flags = _s.lastFlagsIssue;
    if (b == SyncBlock.serviceOff && flags != null) return l.syncErrorText(flags);
    return l.syncBlockText(b);
  }

  Widget _statusCard(AppLocalizations l, SyncStatus s) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, text) = SyncStatusChip.describe(l, s.link);
    final blockText = _blockText(l, s.block);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 32),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    text.isEmpty ? blockText : text,
                    key: const ValueKey('sync_status_text'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              s.lastSync == null
                  ? l.syncNever
                  : l.syncLastAt(FormatUtils.formatDateTime(s.lastSync)),
            ),
            if (s.block != SyncBlock.none && text.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(blockText),
            ],
            if (s.link == SyncLink.offline) ...[
              const SizedBox(height: 8),
              // Right after founding no PC was ever linked: not "lost".
              Text(_otherActive.isEmpty ? l.syncNoPcYet : l.syncWaitingPhone),
            ],
            if (s.block == SyncBlock.licenceNeedsInternet)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('sync_check_licence'),
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                            await _s.confirmLicenceForLinking();
                            await _s.refresh();
                          }),
                  icon: const Icon(Icons.verified_outlined),
                  label: Text(l.syncCheckLicence),
                ),
              ),
            if (s.error != null) ...[
              const SizedBox(height: 8),
              SyncIssueView(s.error!, service: _s, onChanged: _load, textKey: const ValueKey('sync_error_text')),
            ],
            if (s.needsSnapshot) ...[
              const SizedBox(height: 8),
              Text(l.syncRestoreBanner, style: TextStyle(color: scheme.error)),
            ],
            if (s.firstSync) ...[
              const SizedBox(height: 12),
              Text(s.needsSnapshot ? l.syncImportingNote : l.syncFirstProgress),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: s.progress),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _notLinked(AppLocalizations l, SyncStatus s) {
    final block = _startBlock;
    final canStart = block == SyncBlock.none || block == SyncBlock.licenceNeedsInternet;
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.syncIntro, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Text(l.syncLinkToPcNote),
              const SizedBox(height: 8),
              Text(l.syncLimits, style: Theme.of(context).textTheme.bodySmall),
              if (block == null) ...[
                const SizedBox(height: 12),
                Row(
                  key: const ValueKey('sync_checking'),
                  children: [
                    const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(l.syncCheckingSettings)),
                  ],
                ),
              ],
              if (block != null && !canStart) ...[
                const SizedBox(height: 12),
                Text(
                  _blockText(l, block),
                  key: const ValueKey('sync_block_text'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                if (_s.lastFlagsIssue != null)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const ValueKey('sync_flags_retry'),
                      onPressed: _busy
                          ? null
                          : () async {
                              await _s.ensureFlags(force: true);
                              await _load();
                            },
                      icon: const Icon(Icons.refresh),
                      label: Text(l.retry),
                    ),
                  ),
              ],
              if (s.firstSync) ...[
                const SizedBox(height: 12),
                Text(l.syncFirstProgress),
                LinearProgressIndicator(value: s.progress),
              ],
              const SizedBox(height: 16),
              SizedBox(
                height: 56,
                child: FilledButton.icon(
                  key: const ValueKey('sync_join'),
                  onPressed: _busy || block == null || !canStart ? null : _openJoin,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(l.syncLinkToPc),
                ),
              ),
              const SizedBox(height: 20),
              Text(l.syncStartPhoneNote, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('sync_start'),
                onPressed: _busy || block == null || !canStart ? null : _start,
                icon: const Icon(Icons.phonelink_ring),
                label: Text(l.syncStart),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _linked(AppLocalizations l, SyncStatus s) {
    final paused = s.block == SyncBlock.paused;
    return [
      _statusCard(l, s),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const ValueKey('sync_now'),
            onPressed: _busy || s.block != SyncBlock.none || s.link == SyncLink.syncing ? null : () => _run(_s.syncNow),
            icon: const Icon(Icons.sync),
            label: Text(s.link == SyncLink.syncing ? l.syncRunningNow : l.syncNow),
          ),
          if (s.admin)
            OutlinedButton.icon(
              key: const ValueKey('sync_link'),
              onPressed: _busy || s.block != SyncBlock.none ? null : _openLink,
              icon: const Icon(Icons.qr_code_2),
              label: Text(l.linkDevice),
            ),
          OutlinedButton.icon(
            key: const ValueKey('sync_pause'),
            onPressed: _busy ? null : () => _run(paused ? _s.resume : _s.pause),
            icon: Icon(paused ? Icons.play_arrow : Icons.pause),
            label: Text(paused ? l.syncResume : l.syncPause),
          ),
        ],
      ),
      const SizedBox(height: 16),
      Text(l.linkedDevices, style: Theme.of(context).textTheme.titleMedium),
      for (final d in _devices)
        ListTile(
          key: ValueKey('sync_device_${d.id}'),
          leading: Icon(d.platform == 'windows' ? Icons.computer : Icons.phone_android),
          title: Text(d.name),
          subtitle: Text(
            [
              platformLabel(l, d.platform),
              if (d.me) l.thisDevice,
              if (d.admin) l.adminBadge,
              if (d.revoked) l.deviceRemoved,
            ].join(' · '),
          ),
          trailing: s.admin && !d.me && !d.revoked
              ? TextButton(
                  onPressed: _busy ? null : () => _unlink(d),
                  child: Text(l.unlinkDevice),
                )
              : null,
        ),
      const Divider(),
      ListTile(
        key: const ValueKey('sync_conflicts_tile'),
        leading: Badge(
          isLabelVisible: s.conflicts > 0,
          label: Text('${s.conflicts}'),
          child: const Icon(Icons.call_split),
        ),
        title: Text(l.syncConflicts),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => SyncConflictsScreen(service: _s)),
        ),
      ),
      ExpansionTile(
        leading: const Icon(Icons.history),
        title: Text(l.syncLog),
        children: [
          for (final r in _log.take(30))
            ListTile(
              dense: true,
              leading: Icon(r['level'] == 'info' ? Icons.check_circle_outline : Icons.error_outline, size: 18),
              title: Text(l.syncLogLine('${r['level']}', '${r['code']}')),
              subtitle: Text(FormatUtils.formatDateTime(DateTime.tryParse('${r['at']}')?.toLocal())),
            ),
        ],
      ),
      SwitchListTile(
        key: const ValueKey('sync_mobile_data'),
        secondary: const Icon(Icons.signal_cellular_alt),
        title: Text(l.mobileDataTitle),
        subtitle: Text(l.mobileDataNote),
        value: _mobileData,
        onChanged: _busy ? null : (v) => _run(() => _s.setMobileDataAllowed(v)),
      ),
      ListTile(
        key: const ValueKey('sync_lan_help'),
        leading: const Icon(Icons.wifi_find),
        title: Text(l.lanHelpTitle),
        onTap: () => showLanHelp(context),
      ),
      ListTile(
        leading: const Icon(Icons.lock_outline),
        title: Text(l.syncPrivacy),
      ),
      if (_safety != null)
        ListTile(
          key: const ValueKey('sync_rollback'),
          leading: const Icon(Icons.restore),
          title: Text(l.rollbackTitle),
          subtitle: Text(l.rollbackExplain),
          onTap: _busy ? null : _rollback,
        ),
      ListTile(
        key: const ValueKey('sync_leave'),
        leading: const Icon(Icons.link_off),
        title: Text(l.leaveGroup),
        subtitle: Text(l.leaveExplain),
        onTap: _busy ? null : _leave,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: SyncScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l.syncTitle)),
        body: ResponsiveCenter(
          child: ValueListenableBuilder<SyncStatus>(
            valueListenable: _s.status,
            builder: (context, s, _) => ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_busy) const LinearProgressIndicator(),
                ...(s.linked ? _linked(l, s) : _notLinked(l, s)),
                ListTile(
                  key: const ValueKey('sync_diagnostics'),
                  leading: const Icon(Icons.bug_report_outlined),
                  title: Text(l.diagTitle),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => SyncDiagnosticsScreen(service: _s)),
                  ),
                ),
                if (!s.linked) ...[
                  const SizedBox(height: 12),
                  Text(l.syncPrivacy, style: Theme.of(context).textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Documents edited on two devices, numbers issued twice, and other
/// changes that were kept aside (contract 5.2, 5.3, 12).
class SyncConflictsScreen extends StatefulWidget {
  const SyncConflictsScreen({super.key, this.service});
  final SyncService? service;

  @override
  State<SyncConflictsScreen> createState() => _SyncConflictsScreenState();
}

class _SyncConflictsScreenState extends State<SyncConflictsScreen> {
  SyncService get _s => widget.service ?? SyncService.instance;
  List<Map<String, Object?>>? _items;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final items = await _s.openConflicts();
    if (mounted) setState(() => _items = items);
  }

  static Map<String, Object?> _detail(Map<String, Object?> c) {
    try {
      return (jsonDecode('${c['detail']}') as Map).cast<String, Object?>();
    } on FormatException {
      return const {};
    }
  }

  String _kind(AppLocalizations l, String kind) => switch (kind) {
    'concurrent_edit' => l.conflictKindEdit,
    'edit_after_delete' || 'update_after_delete' => l.conflictKindAfterDelete,
    'unique_collision' => l.conflictKindNumber,
    'posted_in_closed_period' => l.conflictKindClosed,
    _ => l.conflictKindOther,
  };

  String _number(Map<String, Object?> c) {
    final d = _detail(c);
    final loser = d['loser'];
    if (loser is Map && loser['f'] is Map) {
      final n = (loser['f'] as Map)['document_number'];
      if (n != null) return '$n';
    }
    if (d['value'] != null) return '${d['value']}';
    final id = '${c['row_id']}';
    return id.length > 6 ? id.substring(0, 6) : id;
  }

  Future<void> _act(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } on SyncException catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          AppLocalizations.of(context).syncErrorText(e.code),
          severity: AppSnackBarSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final items = _items;
    return ScreenAccessGate(
      screenType: SyncConflictsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l.syncConflicts)),
        body: ResponsiveCenter(
          child: items == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(l.conflictsExplain),
                    const SizedBox(height: 12),
                    if (items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(l.conflictsEmpty, key: const ValueKey('conflicts_empty')),
                      ),
                    for (final c in items)
                      Card(
                        key: ValueKey('conflict_${c['conflict_id']}'),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l.conflictDocument(_number(c)),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(_kind(l, '${c['kind']}')),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                children: [
                                  OutlinedButton(
                                    onPressed: _busy ? null : () => _act(() => _s.keepCurrent('${c['conflict_id']}')),
                                    child: Text(l.conflictKeep),
                                  ),
                                  if (c['kind'] == 'concurrent_edit' || c['kind'] == 'edit_after_delete')
                                    FilledButton(
                                      onPressed: _busy ? null : () => _act(() => _s.reapplyCopy('${c['conflict_id']}')),
                                      child: Text(l.conflictReapply),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
