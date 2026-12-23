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
import '../../widgets/app_design_tokens.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import '../../widgets/sync_widgets.dart';
import 'sync_qr_scan_screen.dart';
import 'sync_screen.dart' show platformLabel;

/// The PC displays a delivery ticket. This phone sends the invitation,
/// then approves the PC's request before the owner compares the digits.
class LinkDeviceScreen extends StatefulWidget {
  const LinkDeviceScreen({super.key, this.service, this.scanner});
  final SyncService? service;
  final QrScanner? scanner;

  @override
  State<LinkDeviceScreen> createState() => _LinkDeviceScreenState();
}

class _LinkDeviceScreenState extends State<LinkDeviceScreen> {
  SyncService get _s => widget.service ?? SyncService.instance;
  LinkInvite? _invite;
  Timer? _tick;
  String? _error;
  bool _busy = false;
  String? _deliveryIssue;
  final _alternatives = ExpansibleController();

  @override
  void initState() {
    super.initState();
    unawaited(SyncNet.instance.setSecure(true));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _invite?.state == InviteState.waiting) setState(() {});
    });
    unawaited(_start());
  }

  @override
  void dispose() {
    unawaited(SyncNet.instance.setSecure(false));
    _tick?.cancel();
    _alternatives.dispose();
    _invite?.removeListener(_changed);
    if (_invite?.state != InviteState.approved) _s.cancelInvite();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    _invite?.removeListener(_changed);
    _alternatives.collapse();
    setState(() {
      _deliveryIssue = null;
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
    QrScanResult? result;
    try {
      result =
          await (widget.scanner?.call(context) ??
              Navigator.push<QrScanResult>(
                context,
                MaterialPageRoute(builder: (_) => const SyncQrScanScreen(mode: SyncScanMode.ticket)),
              ));
    } finally {
      // The scanner clears FLAG_SECURE. Restore it on every return, including Back.
      if (mounted) unawaited(SyncNet.instance.setSecure(true));
    }
    if (!mounted || inv.state != InviteState.waiting || _secondsLeft(inv) == 0) return;
    if (result?.alternatives == true) {
      _alternatives.expand();
      return;
    }
    final text = result?.text;
    if (text == null) return;
    setState(() {
      _busy = true;
      _deliveryIssue = null;
    });
    try {
      await _s.deliverToPc(inv, text);
    } on SyncException catch (e) {
      if (mounted) setState(() => _deliveryIssue = e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlink(LinkRequest request) async {
    final ok = await confirmSyncUnlink(context, request.name);
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await _s.unlink(request.id);
      if (mounted) Navigator.pop(context);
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
    final remaining = inv.expiresAt.difference(DateTime.now()).inMilliseconds;
    return remaining <= 0 ? 0 : (remaining + 999) ~/ 1000;
  }

  Widget _refresh(AppLocalizations l, {bool primary = true}) {
    if (primary) {
      return FilledButton.icon(
        key: const ValueKey('link_refresh'),
        style: syncPrimaryStyle,
        onPressed: _busy ? null : _start,
        icon: const Icon(Icons.refresh),
        label: Text(l.linkNewCode),
      );
    }
    return OutlinedButton.icon(
      key: const ValueKey('link_refresh'),
      style: syncSecondaryStyle,
      onPressed: _busy ? null : _start,
      icon: const Icon(Icons.refresh),
      label: Text(l.linkNewCode),
    );
  }

  Widget _methods(AppLocalizations l, LinkInvite inv) {
    final code = inv.shortCode;
    return ExpansionTile(
      key: const ValueKey('link_alternatives'),
      controller: _alternatives,
      title: Text(l.linkOtherMethods),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (code != null) ...[
          Text(l.linkShortCodeTitle, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Semantics(
            label: l.linkShortCodeSemantics(code),
            excludeSemantics: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SelectableText(
                InviteDelivery.formatCode(code),
                key: const ValueKey('link_short_code'),
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.bold, letterSpacing: 2),
              ),
            ),
          ),
          Text(l.linkShortCodeNote, textAlign: TextAlign.center),
          const SizedBox(height: 12),
        ],
        TextButton.icon(
          key: const ValueKey('link_copy_text'),
          style: syncSecondaryStyle,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: inv.text));
            if (mounted) AppSnackBar.show(context, l.copied);
          },
          icon: const Icon(Icons.copy),
          label: Text(l.linkCopyTextAlt),
        ),
        ExpansionTile(
          key: const ValueKey('link_show_qr'),
          title: Text(l.linkShowQr),
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: SyncQr(key: const ValueKey('link_qr'), data: inv.text, size: 216),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(l.invitePcNote, textAlign: TextAlign.center),
      ],
    );
  }

  Widget _body(AppLocalizations l) {
    final inv = _invite;
    if (_error != null) {
      final mobile = _error == SyncIssues.mobileDataOff;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SyncIssueView(
            _error!,
            service: _s,
            onChanged: _start,
            textKey: const ValueKey('link_error'),
            mobilePrimary: mobile,
          ),
          const SizedBox(height: 12),
          _refresh(l, primary: !mobile),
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
                verificationDigits(context, req.code, const ValueKey('link_code')),
                const SizedBox(height: 12),
                Text(l.linkCompare, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('link_approve'),
                      style: syncPrimaryStyle,
                      onPressed: _busy ? null : () => _approve(inv),
                      icon: const Icon(Icons.check),
                      label: Text(l.linkApprove),
                    ),
                    OutlinedButton(
                      key: const ValueKey('link_reject'),
                      style: syncSecondaryStyle,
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
            Icon(Icons.check_circle_outline, size: 48, color: AppDesignTokens.semanticSuccess(context)),
            const SizedBox(height: 12),
            Text(l.linkApproved, textAlign: TextAlign.center),
            if (req != null) ...[
              const SizedBox(height: 12),
              verificationDigits(context, req.code, const ValueKey('link_code')),
              const SizedBox(height: 8),
              Text(l.linkApprovedCheck, textAlign: TextAlign.center),
              TextButton(
                key: const ValueKey('link_unlink_now'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: _busy ? null : () => _unlink(req),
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
            _refresh(l),
          ],
        );
      case InviteState.waiting:
      case InviteState.request:
        break;
    }
    final left = _secondsLeft(inv);
    final expired = left == 0;
    final problem = _deliveryIssue ?? inv.problem;
    return syncLinkLayout(
      context,
      instructions: [
        if (!expired) ...[
          if (inv.deliveredToPc)
            Text(
              l.linkDelivered,
              key: const ValueKey('link_delivered'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            )
          else if (_busy) ...[
            Text(l.linkSending, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
          ] else ...[
            Text(l.linkStep1, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('link_scan_pc'),
              style: syncPrimaryStyle,
              onPressed: () => _scanPc(inv),
              icon: const Icon(Icons.qr_code_scanner),
              label: Text(l.linkScanPc),
            ),
          ],
          const SizedBox(height: 12),
        ],
        Text(
          expired ? l.linkCodeExpired : l.linkExpiresIn(left),
          key: const ValueKey('link_countdown'),
          textAlign: TextAlign.center,
        ),
        if (!expired && problem != null) ...[
          const SizedBox(height: 12),
          SyncIssueView(
            problem,
            service: _s,
            message: switch (_deliveryIssue) {
              'qr_expired' => l.scanTicketValidity,
              'qr_invalid' => l.syncErrorText('not_link_code'),
              _ => null,
            },
            textKey: const ValueKey('link_problem'),
          ),
        ],
      ],
      controls: [
        if (!expired) _methods(l, inv),
        const SizedBox(height: 12),
        _refresh(l, primary: expired),
        TextButton(
          key: const ValueKey('link_cancel'),
          style: syncSecondaryStyle,
          onPressed: () => Navigator.pop(context),
          child: Text(l.linkCancel),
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
          maxWidth: MediaQuery.sizeOf(context).width < 900 ? 600 : Breakpoints.content,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(child: _body(l)),
          ),
        ),
      ),
    );
  }
}
