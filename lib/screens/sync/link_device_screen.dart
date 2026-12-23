import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show SyncException;

import '../../localization/app_localizations.dart';
import '../../localization/sync_strings.dart';
import '../../sync/lan_discovery.dart';
import '../../sync/invite_delivery.dart';
import '../../sync/sync_issue.dart';
import '../../sync/sync_service.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import '../../widgets/sync_widgets.dart';
import 'sync_qr_scan_screen.dart';
import 'sync_screen.dart' show platformLabel;

/// "Link a PC to this phone" (contract 6.5, 12; Windows decision 10): the
/// PC has no camera, so the link text under the QR is the main path. Relay
/// only (phones run no LAN server). The QR lives two minutes, is single
/// use and is judged by this phone's clock; a countdown and a one-tap
/// refresh are always visible. No screenshots while it shows.
class LinkDeviceScreen extends StatefulWidget {
  const LinkDeviceScreen({super.key, this.service});
  final SyncService? service;

  @override
  State<LinkDeviceScreen> createState() => _LinkDeviceScreenState();
}

class _LinkDeviceScreenState extends State<LinkDeviceScreen> {
  SyncService get _s => widget.service ?? SyncService.instance;
  LinkInvite? _invite;
  Timer? _tick;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    SyncNet.instance.setSecure(true);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_start());
  }

  @override
  void dispose() {
    SyncNet.instance.setSecure(false);
    _tick?.cancel();
    _invite?.removeListener(_changed);
    if (_invite?.state != InviteState.approved) _s.cancelInvite();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    _invite?.removeListener(_changed);
    setState(() {
      _error = null;
      _invite = null;
    });
    try {
      final inv = await _s.startInvite();
      if (!mounted) {
        // The screen closed while the invite was being set up.
        _s.cancelInvite();
        return;
      }
      inv.addListener(_changed);
      setState(() => _invite = inv);
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.code);
    } on Object catch (e) {
      if (mounted) setState(() => _error = SyncIssues.classify(e, networkPresent: true));
    }
  }

  Future<void> _scanPc(LinkInvite inv) async {
    final l = AppLocalizations.of(context);
    final r = await Navigator.push<QrScanResult>(
      context,
      MaterialPageRoute(builder: (_) => SyncQrScanScreen(accept: InviteDelivery.isTicket)),
    );
    final text = r?.text;
    if (!mounted || text == null) return;
    setState(() => _busy = true);
    try {
      await _s.deliverToPc(inv, text);
    } on SyncException catch (e) {
      if (mounted) AppSnackBar.show(context, l.syncErrorText(e.code), severity: AppSnackBarSeverity.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve(LinkInvite inv) async {
    setState(() => _busy = true);
    try {
      await _s.approve(inv);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int _secondsLeft(LinkInvite inv) {
    final left = inv.expiresAt.difference(DateTime.now()).inSeconds;
    return left < 0 ? 0 : left;
  }

  static String _spaced(String code) =>
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

  Widget _codeText(String code) => Semantics(
    label: AppLocalizations.of(context).linkCodeSemantics(code),
    excludeSemantics: true,
    child: _codeDigits(code),
  );

  Widget _codeDigits(String code) => Directionality(
    textDirection: TextDirection.ltr,
    child: Text(
      _spaced(code),
      key: const ValueKey('link_code'),
      style: Theme.of(context).textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.bold,
        letterSpacing: 4,
      ),
    ),
  );

  Widget _body(AppLocalizations l) {
    final inv = _invite;
    if (_error != null) {
      return Column(
        children: [
          SyncIssueView(_error!, service: _s, onChanged: _start, textKey: const ValueKey('link_error')),
          const SizedBox(height: 12),
          FilledButton(onPressed: _start, child: Text(l.linkNewCode)),
        ],
      );
    }
    if (inv == null) return const Center(child: CircularProgressIndicator());
    final req = inv.request;
    switch (inv.state) {
      case InviteState.request when req != null:
        return Card(
          key: const ValueKey('link_request'),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Text(
                  l.linkRequestFrom(req.name, platformLabel(l, req.platform)),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                _codeText(req.code),
                const SizedBox(height: 12),
                Text(l.linkCompare, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('link_approve'),
                      onPressed: _busy ? null : () => _approve(inv),
                      icon: const Icon(Icons.check),
                      label: Text(l.linkApprove),
                    ),
                    OutlinedButton(
                      key: const ValueKey('link_reject'),
                      onPressed: _busy ? null : () => _s.reject(inv),
                      child: Text(l.linkReject),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      case InviteState.approved:
        return Column(
          key: const ValueKey('link_approved'),
          children: [
            const Icon(Icons.check_circle, size: 64, color: Colors.green),
            const SizedBox(height: 12),
            Text(l.linkApproved, textAlign: TextAlign.center),
            if (req != null) ...[
              const SizedBox(height: 12),
              _codeText(req.code),
              const SizedBox(height: 8),
              Text(l.linkApprovedCheck, textAlign: TextAlign.center),
              TextButton(
                key: const ValueKey('link_unlink_now'),
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        try {
                          await _s.unlink(req.id);
                        } on SyncException catch (e) {
                          if (mounted) {
                            AppSnackBar.show(context, l.syncErrorText(e.code), severity: AppSnackBarSeverity.error);
                          }
                        }
                        if (mounted) Navigator.pop(context);
                      },
                child: Text(l.linkUnlinkNow),
              ),
            ],
          ],
        );
      case InviteState.rejected:
      case InviteState.expired:
      case InviteState.failed:
        return Column(
          children: [
            if (inv.state == InviteState.rejected)
              Text(l.linkRejected, key: const ValueKey('link_error'))
            else
              SyncIssueView(inv.error ?? 'qr_expired', service: _s, textKey: const ValueKey('link_error')),
            const SizedBox(height: 12),
            FilledButton(onPressed: _start, child: Text(l.linkNewCode)),
          ],
        );
      case InviteState.waiting:
      case InviteState.request:
        break;
    }
    final left = _secondsLeft(inv);
    final expired = left == 0;
    return Column(
      children: [
        Text(l.invitePcNote, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(l.linkStep1),
        Text(l.linkStep2),
        Text(l.linkStep3),
        const SizedBox(height: 16),
        // Primary: the PC shows a code, this phone scans it (no typing).
        SizedBox(
          height: 56,
          child: FilledButton.icon(
            key: const ValueKey('link_scan_pc'),
            onPressed: expired || _busy ? null : () => _scanPc(inv),
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(l.linkScanPc),
          ),
        ),
        const SizedBox(height: 4),
        Text(l.linkScanPcNote, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        if (inv.deliveredToPc) ...[
          const SizedBox(height: 8),
          Text(l.linkDelivered, key: const ValueKey('link_delivered'), textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold)),
        ],
        // Secondary: a short code typed on the PC.
        if (inv.shortCode != null && !expired) ...[
          const SizedBox(height: 16),
          Text(l.linkShortCodeTitle, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Semantics(
            label: l.linkShortCodeSemantics(inv.shortCode!),
            excludeSemantics: true,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: SelectableText(
                InviteDelivery.formatCode(inv.shortCode!),
                key: const ValueKey('link_short_code'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold, letterSpacing: 2),
              ),
            ),
          ),
          Text(l.linkShortCodeNote, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        ],
        const SizedBox(height: 16),
        Opacity(
          opacity: expired ? 0.15 : 1,
          child: Semantics(
            label: l.linkQrSemantics,
            image: true,
            excludeSemantics: true,
            child: SyncQr(key: const ValueKey('link_qr'), data: inv.text),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          expired ? l.linkCodeExpired : l.linkExpiresIn(left),
          key: const ValueKey('link_countdown'),
        ),
        if (!expired) Text(l.linkWaitingScan),
        if (!expired && inv.problem != null) ...[
          const SizedBox(height: 8),
          SyncIssueView(inv.problem!, service: _s, textKey: const ValueKey('link_problem')),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            // Last resort: copy the whole link text.
            TextButton.icon(
              key: const ValueKey('link_copy_text'),
              onPressed: expired
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: inv.text));
                      if (mounted) AppSnackBar.show(context, l.copied);
                    },
              icon: const Icon(Icons.copy),
              label: Text(l.linkCopyTextAlt),
            ),
            OutlinedButton.icon(
              key: const ValueKey('link_refresh'),
              onPressed: _start,
              icon: const Icon(Icons.refresh),
              label: Text(l.linkNewCode),
            ),
            TextButton(
              key: const ValueKey('link_cancel'),
              onPressed: () => Navigator.pop(context),
              child: Text(l.linkCancel),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: LinkDeviceScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l.invitePcTitle)),
        body: ResponsiveCenter(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(child: _body(l)),
          ),
        ),
      ),
    );
  }
}
