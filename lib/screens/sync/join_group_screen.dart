import 'dart:async';

import 'package:flutter/material.dart';
import 'package:waraqatak_sync/waraqatak_sync.dart' show SyncException;

import '../../localization/app_localizations.dart';
import '../../localization/sync_strings.dart';
import '../../sync/lan_discovery.dart';
import '../../sync/sync_gate.dart';
import '../../sync/sync_issue.dart';
import '../../sync/sync_service.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/responsive.dart';
import '../../widgets/sync_widgets.dart';
import 'sync_qr_scan_screen.dart';

Future<QrScanResult?> _cameraScan(BuildContext context) =>
    Navigator.push<QrScanResult>(context, MaterialPageRoute(builder: (_) => const SyncQrScanScreen()));

/// This phone joins the group shown on the PC (contract 6.5, 10.2), in at
/// most three steps: scan the PC's code (or paste its text), the PC
/// approves, compare the 6 digits on both screens. Data on this phone is
/// backed up and replaced, never merged (Windows reading A7).
class JoinGroupScreen extends StatefulWidget {
  const JoinGroupScreen({super.key, this.service, this.scanner, this.scanOnOpen = false});
  final bool scanOnOpen;
  final SyncService? service;
  final QrScanner? scanner;

  @override
  State<JoinGroupScreen> createState() => _JoinGroupScreenState();
}

class _JoinGroupScreenState extends State<JoinGroupScreen> {
  SyncService get _s => widget.service ?? SyncService.instance;
  final _text = TextEditingController();
  JoinAttempt? _attempt;
  String? _error;
  bool _busy = false;
  bool _paste = false;
  bool _secure = false;
  int _submission = 0;
  SyncBlock? _block;

  bool get _canJoin =>
      _block == SyncBlock.none || _block == SyncBlock.paused || _block == SyncBlock.licenceNeedsInternet;

  void _applySecure() {
    final want = (_attempt == null && _paste) || _attempt?.state == JoinState.confirm;
    if (want == _secure) return;
    _secure = want;
    unawaited(SyncNet.instance.setSecure(want));
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadBlock());
  }

  Future<void> _loadBlock() async {
    final b = await _s.startBlock();
    if (!mounted) return;
    setState(() => _block = b);
    if (widget.scanOnOpen && _canJoin) await _scan();
  }

  @override
  void dispose() {
    if (_secure) unawaited(SyncNet.instance.setSecure(false));
    final a = _attempt;
    a?.removeListener(_changed);
    if (a != null && (a.state == JoinState.sending || a.state == JoinState.waiting)) {
      _s.abandonJoin(a);
    }
    _text.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final state = _attempt?.state;
    setState(() {});
    if (state == JoinState.done) {
      // Home observes the actual status, including pending data or a sync error.
      Navigator.pop(context, true);
    }
  }

  Future<void> _scan() async {
    QrScanResult? result;
    try {
      result = await (widget.scanner ?? _cameraScan)(context);
    } finally {
      // The scanner clears FLAG_SECURE even if the owner just presses Back.
      if (mounted) {
        _secure = false;
        _applySecure();
      }
    }
    if (!mounted) return;
    if (result?.paste == true) {
      setState(() => _paste = true);
      _applySecure();
      return;
    }
    final text = result?.text?.trim();
    if (text == null || text.isEmpty) return;
    _text.text = text;
    await _go();
  }

  void _cancel() {
    _submission++;
    final a = _attempt;
    if (a != null) {
      a.removeListener(_changed);
      _s.abandonJoin(a);
    }
    setState(() {
      _busy = false;
      _attempt = null;
      _error = null;
      _text.clear();
    });
  }

  void _discardInvalidCode(String? code) {
    if (const {'qr_expired', 'qr_used', 'pairing_slot_used', 'code_mismatch'}.contains(code)) _text.clear();
  }

  Future<void> _go() async {
    if (_busy || !_canJoin) return;
    if (_text.text.trim().isEmpty) {
      setState(() => _error = 'paste_empty');
      return;
    }
    final submission = ++_submission;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final b = await _s.confirmLicenceForLinking();
      if (!mounted || submission != _submission) return;
      setState(() => _block = b);
      if (b != SyncBlock.none && b != SyncBlock.paused) return;
      final a = await _s.startJoin(_text.text);
      if (!mounted || submission != _submission) {
        _s.abandonJoin(a);
        return;
      }
      a.addListener(_changed);
      setState(() => _attempt = a);
    } on SyncException catch (e) {
      if (mounted && submission == _submission) {
        _discardInvalidCode(e.code);
        setState(() => _error = e.message == 'pc_not_found' ? 'pc_not_found' : e.code);
      }
    } on Object catch (e) {
      if (mounted && submission == _submission) {
        setState(() => _error = SyncIssues.classify(e, networkPresent: true));
      }
    } finally {
      if (mounted && submission == _submission) setState(() => _busy = false);
    }
  }

  Widget _issue(AppLocalizations l, String code) => SyncIssueView(
    code,
    service: _s,
    message: code == 'qr_expired' ? l.syncErrorText('qr_expired_join') : null,
    onChanged: _attempt == null ? _go : null,
    textKey: const ValueKey('join_error'),
  );

  Widget _warning(AppLocalizations l) =>
      Text(l.joinReplaceNote, key: const ValueKey('join_import_warning'), style: Theme.of(context).textTheme.bodyLarge);

  Widget _entry(AppLocalizations l) {
    final block = _block;
    final why = switch (block) {
      SyncBlock.serviceOff => _s.lastFlagsIssue,
      SyncBlock.licenceNeedsInternet || SyncBlock.licenceNeeded => _s.lastLicenceIssue,
      _ => null,
    };
    return syncLinkLayout(
      context,
      instructions: [
        Text(l.joinStep1, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        _warning(l),
      ],
      controls: [
        if (block != null && block != SyncBlock.none && block != SyncBlock.paused) ...[
          Text(
            why != null
                ? l.syncErrorText(why)
                : block == SyncBlock.licenceNeeded
                ? l.joinNeedsLicence
                : l.syncBlockText(block),
            key: const ValueKey('join_blocked'),
          ),
          const SizedBox(height: 12),
        ],
        if (!_paste)
          FilledButton.icon(
            key: const ValueKey('join_scan'),
            style: syncPrimaryStyle,
            onPressed: _canJoin ? _scan : null,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(l.joinScan),
          )
        else
          OutlinedButton.icon(
            key: const ValueKey('join_scan'),
            style: syncSecondaryStyle,
            onPressed: _canJoin ? _scan : null,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(l.joinScan),
          ),
        const SizedBox(height: 8),
        Text(l.joinCameraNote),
        const SizedBox(height: 12),
        if (!_paste)
          TextButton(
            key: const ValueKey('join_paste_toggle'),
            style: syncSecondaryStyle,
            onPressed: () => setState(() => _paste = true),
            child: Text(l.joinPasteInstead),
          )
        else ...[
          TextField(
            key: const ValueKey('join_text'),
            controller: _text,
            minLines: 2,
            maxLines: 4,
            autocorrect: false,
            enableSuggestions: false,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: l.joinField, border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('join_continue'),
            style: syncPrimaryStyle,
            onPressed: _canJoin ? _go : null,
            child: Text(l.joinContinue),
          ),
        ],
        if (_error != null) ...[const SizedBox(height: 8), _issue(l, _error!)],
        if (block == SyncBlock.none && _error == null) ...[const SizedBox(height: 12), Text(l.joinNeedsInternet)],
      ],
    );
  }

  List<Widget> _pending(AppLocalizations l, {required bool waiting}) => [
    const Center(child: CircularProgressIndicator()),
    const SizedBox(height: 16),
    Text(
      waiting ? l.joinWaiting : l.joinSending,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 16),
    OutlinedButton(
      key: const ValueKey('join_cancel'),
      style: syncSecondaryStyle,
      onPressed: _cancel,
      child: Text(l.joinCancel),
    ),
  ];

  List<Widget> _content(AppLocalizations l) {
    final a = _attempt;
    if (a == null) return _busy ? _pending(l, waiting: false) : [_entry(l)];
    switch (a.state) {
      case JoinState.sending:
      case JoinState.waiting:
        return _pending(l, waiting: a.state == JoinState.waiting);
      case JoinState.confirm:
        return [
          Text(l.joinCompare, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          verificationDigits(context, a.code ?? '', const ValueKey('join_code')),
          const SizedBox(height: 16),
          _warning(l),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('join_confirm'),
            style: syncPrimaryStyle,
            onPressed: () => _s.confirmJoin(a),
            child: Text(l.joinConfirm),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('join_mismatch'),
            style: syncSecondaryStyle,
            onPressed: () => _s.abandonJoin(a, mismatch: true),
            child: Text(l.joinMismatch),
          ),
        ];
      case JoinState.joining:
        return [
          Text(l.syncImportingNote, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          ValueListenableBuilder<SyncStatus>(
            valueListenable: _s.status,
            builder: (context, s, _) => LinearProgressIndicator(value: s.progress),
          ),
        ];
      case JoinState.done:
        final status = _s.status.value;
        return [Text(status.needsSnapshot ? l.joinIncomplete : l.joinDone, textAlign: TextAlign.center)];
      case JoinState.failed:
        if (_s.isLinked) {
          // Retrying a used invitation cannot repair a transfer after admission.
          return [
            _issue(l, a.error ?? 'needs_snapshot'),
            const SizedBox(height: 12),
            FilledButton(style: syncPrimaryStyle, onPressed: () => Navigator.pop(context), child: Text(l.close)),
          ];
        }
        return [
          _issue(l, a.error ?? 'pairing_rejected'),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('join_retry'),
            style: syncPrimaryStyle,
            onPressed: () => setState(() {
              a.removeListener(_changed);
              _discardInvalidCode(a.error);
              _attempt = null;
            }),
            child: Text(l.retry),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    _applySecure();
    return ScreenAccessGate(
      screenType: JoinGroupScreen,
      child: PopScope(
        // No leaving while the shop data is being joined.
        canPop: _attempt?.state != JoinState.joining,
        child: Scaffold(
          appBar: AppBar(title: Text(l.joinTitle), automaticallyImplyLeading: _attempt?.state != JoinState.joining),
          body: ResponsiveCenter(
            maxWidth: MediaQuery.sizeOf(context).width < 900 ? 600 : Breakpoints.content,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _content(l)),
            ),
          ),
        ),
      ),
    );
  }
}
