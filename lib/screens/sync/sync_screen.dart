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
import '../../widgets/sync_presentation.dart';
import '../../widgets/sync_widgets.dart';
import '../database_diagnostic_screen.dart';
import '../license_screen.dart';
import 'join_group_screen.dart';
import 'link_device_screen.dart';
import 'sync_diagnostics_screen.dart';

String platformLabel(AppLocalizations l, String p) => p == 'windows' ? l.platformWindows : l.platformPhone;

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
  List<SyncDevice>? _devices;
  int _loadId = 0;
  String? _setupError;
  List<Map<String, Object?>> _log = const [];
  String? _safety;
  bool _busy = false;
  SyncBlock? _startBlock;
  bool _mobileData = true;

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
    final id = ++_loadId;
    final status = _s.status.value;
    if (status.firstSync) return;
    if (SyncPresentation.isSetup(status)) {
      await _s.ensureFlags();
      final block = await _s.startBlock();
      if (!mounted || id != _loadId) return;
      setState(() {
        _devices = null;
        _safety = null;
        _startBlock = block;
      });
      return;
    }
    final md = await _s.mobileDataAllowed();
    final devices = await _s.devices();
    final log = await _s.recentLog();
    final safety = await _s.safetyBackupPath();
    if (!mounted || id != _loadId) return;
    setState(() {
      _startBlock = null;
      _setupError = null;
      _mobileData = md;
      _devices = devices;
      _log = log;
      _safety = safety;
    });
  }

  Future<void> _run(Future<void> Function() f) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _setupError = null;
    });
    try {
      await f();
    } on SyncException catch (e) {
      if (!mounted) return;
      if (SyncPresentation.isSetup(_s.status.value)) {
        setState(() => _setupError = e.code);
      } else {
        AppSnackBar.show(
          context,
          AppLocalizations.of(context).syncErrorText(e.code),
          severity: AppSnackBarSeverity.error,
        );
      }
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _busy = false);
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

  Future<void> _openJoin() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => JoinGroupScreen(service: _s, scanOnOpen: true)),
    );
    if (mounted && _s.isLinked && !_s.status.value.linked) await _s.refresh();
    if (mounted) await _load();
  }

  bool get _hasPc => _devices?.any((d) => !d.me && !d.revoked && d.platform == 'windows') ?? false;

  Future<void> _openLink() async {
    if (_hasPc) {
      AppSnackBar.show(
        context,
        AppLocalizations.of(context).syncErrorText('pc_already_linked'),
        severity: AppSnackBarSeverity.warning,
      );
      return;
    }
    await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => LinkDeviceScreen(service: _s)));
    if (mounted) await _load();
  }

  Future<void> _unlink(SyncDevice d) async {
    if (await confirmSyncUnlink(context, d.name)) await _run(() => _s.unlink(d.id));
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

  Future<void> _openRecovery(Widget screen) async {
    await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    setState(() => _setupError = null);
    if (_s.isLinked) await _s.refresh();
    if (mounted) await _load();
  }

  void _review() {
    Navigator.push<void>(context, MaterialPageRoute(builder: (_) => SyncConflictsScreen(service: _s)));
  }

  void _report() {
    Navigator.push<void>(context, MaterialPageRoute(builder: (_) => SyncDiagnosticsScreen(service: _s)));
  }

  Widget _action(String key, String label, IconData icon, VoidCallback? onPressed, {bool primary = true}) {
    if (primary) {
      return FilledButton.icon(
        key: ValueKey(key),
        style: syncPrimaryStyle,
        onPressed: _busy ? null : onPressed,
        icon: Icon(icon),
        label: Text(label),
      );
    }
    return OutlinedButton.icon(
      key: ValueKey(key),
      style: syncSecondaryStyle,
      onPressed: _busy ? null : onPressed,
      icon: Icon(icon),
      label: Text(label),
    );
  }

  Widget _syncButton(AppLocalizations l, SyncStatus s, {bool primary = true}) {
    final running = s.firstSync || s.link == SyncLink.syncing;
    final enabled = !running && s.block == SyncBlock.none && s.link != SyncLink.paused && s.error != 'sync_disabled';
    return _action(
      'sync_now',
      running ? l.syncRunningNow : l.syncNow,
      Icons.sync,
      enabled ? () => _run(_s.syncNow) : null,
      primary: primary,
    );
  }

  Widget _primary(AppLocalizations l, SyncStatus s, SyncPrimary action) {
    return switch (action) {
      SyncPrimary.sync => _syncButton(l, s),
      SyncPrimary.link => _action('sync_link', l.linkDevice, Icons.add_link, _openLink),
      SyncPrimary.resume => _action('sync_pause', l.syncResume, Icons.play_arrow, () => _run(_s.resume)),
      SyncPrimary.review => FilledButton.icon(
        key: const ValueKey('sync_conflicts_tile'),
        style: syncPrimaryStyle,
        onPressed: _busy ? null : _review,
        icon: Badge(
          backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          label: Text('${s.conflicts}'),
          child: const Icon(Icons.rule),
        ),
        label: Text(l.syncConflicts),
      ),
      SyncPrimary.retryFlags => _action(
        'sync_flags_retry',
        l.retry,
        Icons.refresh,
        () => _run(() async {
          await _s.ensureFlags(force: true);
          if (_s.isLinked) await _s.refresh();
        }),
      ),
      SyncPrimary.checkLicence => _action(
        'sync_check_licence',
        l.syncCheckLicence,
        Icons.verified_outlined,
        () => _run(() async {
          await _s.confirmLicenceForLinking();
          if (_s.isLinked) await _s.refresh();
        }),
      ),
      SyncPrimary.openLicence => _action(
        'sync_open_licence',
        l.syncOpenLicence,
        Icons.verified_outlined,
        () => _openRecovery(const LicenseScreen()),
      ),
      SyncPrimary.openHealth => _action(
        'sync_open_health',
        l.syncOpenHealth,
        Icons.health_and_safety_outlined,
        () => _openRecovery(const DatabaseDiagnosticScreen()),
      ),
      SyncPrimary.report => _action('sync_diagnostics', l.diagTitle, Icons.description_outlined, _report),
      // Setup has two source choices. SyncIssueView owns the mobile-data action.
      SyncPrimary.setup || SyncPrimary.mobileData || SyncPrimary.none => const SizedBox.shrink(),
    };
  }

  List<Widget> _sources(AppLocalizations l, SyncPresentation presentation) {
    final enabled = _startBlock == SyncBlock.none || _startBlock == SyncBlock.licenceNeedsInternet;
    return [
      const SizedBox(height: 16),
      Text(l.syncIntro, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 16),
      Text(l.syncSourcePc),
      const SizedBox(height: 8),
      _action(
        'sync_join',
        l.syncLinkToPc,
        Icons.qr_code_scanner,
        enabled ? _openJoin : null,
        primary: presentation.primary == SyncPrimary.setup,
      ),
      const SizedBox(height: 16),
      Text(l.syncSourcePhone),
      const SizedBox(height: 8),
      _action('sync_start', l.syncStart, Icons.phone_android, enabled ? _start : null, primary: false),
      const SizedBox(height: 16),
      Text(l.syncReplaceSummary),
    ];
  }

  Widget _statusCard(AppLocalizations l, SyncStatus s, SyncPresentation presentation) {
    final theme = Theme.of(context);
    final setup = SyncPresentation.isSetup(s);
    final checking = setup && _startBlock == null && !s.firstSync;
    final headline = presentation.headline;
    final explanation = presentation.explanation(l);
    final issue = presentation.issue;
    final blocked = setup || presentation.block != SyncBlock.none;
    return Card(
      color: theme.colorScheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (checking)
              Row(
                key: const ValueKey('sync_checking'),
                children: [
                  const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l.syncCheckingSettings)),
                ],
              )
            else ...[
              Row(
                children: [
                  Icon(headline.icon, color: headline.color(context)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      headline.text(l),
                      key: const ValueKey('sync_status_text'),
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              if (!setup) ...[
                const SizedBox(height: 8),
                Text(s.lastSync == null ? l.syncNever : l.syncLastAt(FormatUtils.formatDateTime(s.lastSync))),
                if (s.link == SyncLink.local) Text(l.syncStatusLocal),
                if (s.link == SyncLink.internet) Text(l.syncStatusInternet),
              ],
              if (issue != null) ...[
                const SizedBox(height: 8),
                SyncIssueView(
                  issue,
                  service: _s,
                  onChanged: _load,
                  textKey: blocked ? const ValueKey('sync_block_text') : const ValueKey('sync_error_text'),
                  mobilePrimary: presentation.primary == SyncPrimary.mobileData,
                ),
              ] else if (explanation != null) ...[
                const SizedBox(height: 8),
                Text(explanation, key: presentation.block == SyncBlock.none ? null : const ValueKey('sync_block_text')),
              ] else if (headline == SyncHeadline.waiting && _devices != null) ...[
                const SizedBox(height: 8),
                Text(l.syncWaitingPhone),
              ],
              if (s.needsSnapshot) ...[
                const SizedBox(height: 12),
                Text(l.syncRestoreBanner, key: const ValueKey('sync_restore_notice'), style: theme.textTheme.bodyLarge),
              ],
              if (s.firstSync) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: s.progress),
              ] else if (_busy)
                const LinearProgressIndicator(),
              if ((!setup || !s.firstSync) &&
                  presentation.primary != SyncPrimary.setup &&
                  presentation.primary != SyncPrimary.none &&
                  presentation.primary != SyncPrimary.mobileData) ...[
                const SizedBox(height: 12),
                _primary(l, s, presentation.primary),
              ],
            ],
            if (setup && !s.firstSync) ..._sources(l, presentation),
          ],
        ),
      ),
    );
  }

  Widget _device(AppLocalizations l, SyncDevice d, {required bool admin}) {
    final icon = Icon(d.platform == 'windows' ? Icons.computer : Icons.phone_android);
    final subtitle = Text(
      [
        platformLabel(l, d.platform),
        if (d.me) l.thisDevice,
        if (d.admin) l.adminBadge,
        if (d.revoked) l.deviceRemoved,
      ].join(' · '),
    );
    final key = ValueKey('sync_device_${d.id}');
    if (!admin || d.me || d.revoked) {
      return ListTile(key: key, leading: icon, title: Text(d.name), subtitle: subtitle);
    }
    return ExpansionTile(
      key: key,
      leading: icon,
      title: Text(d.name),
      subtitle: subtitle,
      children: [
        ListTile(
          key: ValueKey('sync_unlink_${d.id}'),
          leading: const Icon(Icons.link_off),
          title: Text(l.unlinkDevice),
          textColor: Theme.of(context).colorScheme.error,
          onTap: _busy ? null : () => _unlink(d),
        ),
      ],
    );
  }

  Widget _limits(AppLocalizations l) => ExpansionTile(
    key: const ValueKey('sync_limits'),
    title: Text(l.syncLimitsTitle),
    childrenPadding: const EdgeInsets.all(16),
    children: [Text(l.syncLimits)],
  );

  Widget _history(AppLocalizations l) => ExpansionTile(
    key: const ValueKey('sync_history'),
    leading: const Icon(Icons.history),
    title: Text(l.syncLog),
    children: [
      if (_log.isEmpty) ListTile(key: const ValueKey('sync_history_empty'), title: Text(l.syncHistoryEmpty)),
      for (final r in _log.take(30))
        ExpansionTile(
          title: Text(l.syncLogLine('${r['level']}', '${r['code']}')),
          subtitle: Text(FormatUtils.formatDateTime(DateTime.tryParse('${r['at']}')?.toLocal())),
          children: [
            if (RegExp(r'^[a-z0-9_]{1,64}$').hasMatch('${r['code']}'))
              SelectableText('${r['code']}', textDirection: TextDirection.ltr),
          ],
        ),
    ],
  );

  Widget _more(AppLocalizations l, SyncStatus s, SyncPresentation presentation) {
    final setup = SyncPresentation.isSetup(s);
    final revoked = _devices?.where((d) => d.revoked);
    return ExpansionTile(
      key: const ValueKey('sync_more'),
      title: Text(l.syncMoreOptions),
      children: [
        if (!setup) ...[
          if (presentation.primary != SyncPrimary.sync) _syncButton(l, s, primary: false),
          if (presentation.primary != SyncPrimary.resume)
            ListTile(
              key: const ValueKey('sync_pause'),
              leading: const Icon(Icons.pause_circle_outline),
              title: Text(l.syncPause),
              onTap: _busy || s.firstSync ? null : () => _run(_s.pause),
            ),
          if (presentation.headline == SyncHeadline.paused && s.error != null && presentation.issue == null)
            ExpansionTile(
              title: Text(l.syncViewDetails),
              children: [
                SyncIssueView(
                  s.error!,
                  service: _s,
                  showMobileAction: false,
                  textKey: const ValueKey('sync_error_text'),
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
          _history(l),
          if (revoked != null && revoked.isNotEmpty)
            ExpansionTile(
              key: const ValueKey('sync_revoked_devices'),
              title: Text(l.syncPreviousDevices),
              children: [for (final d in revoked) _device(l, d, admin: s.admin)],
            ),
        ],
        ExpansionTile(
          key: const ValueKey('sync_privacy'),
          leading: const Icon(Icons.lock_outline),
          title: Text(l.syncPrivacyTitle),
          childrenPadding: const EdgeInsets.all(16),
          children: [Text(l.syncPrivacy)],
        ),
        if (!setup) _limits(l),
        if (presentation.primary != SyncPrimary.report)
          ListTile(
            key: const ValueKey('sync_diagnostics'),
            leading: const Icon(Icons.description_outlined),
            title: Text(l.diagTitle),
            onTap: _report,
          ),
      ],
    );
  }

  Widget _danger(AppLocalizations l, SyncStatus s) {
    final disabled = _busy || s.firstSync;
    final error = Theme.of(context).colorScheme.error;
    return ExpansionTile(
      key: const ValueKey('sync_danger'),
      title: Text(l.syncDangerTitle),
      children: [
        ListTile(
          key: const ValueKey('sync_leave'),
          leading: const Icon(Icons.link_off),
          title: Text(l.leaveGroup),
          textColor: error,
          onTap: disabled ? null : _leave,
        ),
        if (_safety?.isNotEmpty == true)
          ListTile(
            key: const ValueKey('sync_rollback'),
            leading: const Icon(Icons.restore),
            title: Text(l.rollbackTitle),
            textColor: error,
            onTap: disabled ? null : _rollback,
          ),
      ],
    );
  }

  Widget _home(AppLocalizations l, SyncStatus s) {
    final setup = SyncPresentation.isSetup(s);
    final presentation = SyncPresentation.resolve(
      s,
      setupBlock: _startBlock,
      setupError: _setupError,
      lastFlagsIssue: _s.lastFlagsIssue,
      lastLicenceIssue: _s.lastLicenceIssue,
      devices: _devices,
    );
    final active = _devices?.where((d) => !d.revoked);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _statusCard(l, s, presentation),
          const SizedBox(height: 12),
          Row(
            key: const ValueKey('sync_beta_note'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.science_outlined, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: Text(l.syncBetaNote, style: Theme.of(context).textTheme.bodySmall)),
            ],
          ),
          const SizedBox(height: 24),
          if (setup)
            _limits(l)
          else ...[
            if (s.conflicts > 0 && presentation.primary != SyncPrimary.review)
              ListTile(
                key: const ValueKey('sync_conflicts_tile'),
                leading: const Icon(Icons.rule),
                title: Text(l.syncConflicts),
                trailing: Text('${s.conflicts}'),
                onTap: _review,
              ),
            Row(
              children: [
                Expanded(child: Text(l.linkedDevices, style: Theme.of(context).textTheme.titleMedium)),
                if (active != null) Text('${active.length}'),
              ],
            ),
            if (active != null)
              for (final d in active) _device(l, d, admin: s.admin),
            if (s.admin && active != null && !_hasPc && presentation.primary != SyncPrimary.link)
              _action(
                'sync_link',
                l.linkDevice,
                Icons.add_link,
                s.block == SyncBlock.none && !s.firstSync && s.link != SyncLink.paused && s.error != 'sync_disabled'
                    ? _openLink
                    : null,
                primary: false,
              ),
            const SizedBox(height: 24),
          ],
          _more(l, s, presentation),
          if (!setup) _danger(l, s),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: SyncScreen,
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        appBar: AppBar(title: syncBetaTitle(l.syncTitle)),
        body: ResponsiveCenter(
          child: ValueListenableBuilder<SyncStatus>(
            valueListenable: _s.status,
            builder: (context, s, _) => _home(l, s),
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
