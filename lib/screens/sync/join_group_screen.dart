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

/// Opens the pairing QR scan screen and returns its result (scanned text, or
/// "paste instead"). Replaceable in widget tests (no camera there).
typedef QrScanner = Future<QrScanResult?> Function(BuildContext context);

Future<QrScanResult?> _cameraScan(BuildContext context) => Navigator.push<QrScanResult>(
  context,
  MaterialPageRoute(builder: (_) => const SyncQrScanScreen()),
);

/// This phone joins the group shown on the PC (contract 6.5, 10.2), in at
/// most three steps: scan the PC's code (or paste its text), the PC
/// approves, compare the 6 digits on both screens. Data on this phone is
/// backed up and replaced, never merged (Windows reading A7).
class JoinGroupScreen extends StatefulWidget {
  const JoinGroupScreen({super.key, this.service, this.scanner});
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
  SyncBlock? _block;

  /// FLAG_SECURE only while a secret is on screen: the 6 digits, or the
  /// link text field (the text is the QR's content).
  bool _secure = false;

  void _applySecure() {
    final want = _paste || _attempt?.state == JoinState.confirm;
    if (want == _secure) return;
    _secure = want;
    SyncNet.instance.setSecure(want);
  }

  @override
  void initState() {
    super.initState();
    _loadBlock();
  }

  Future<void> _loadBlock() async {
    final b = await _s.startBlock();
    if (mounted) setState(() => _block = b);
  }

  @override
  void dispose() {
    if (_secure) SyncNet.instance.setSecure(false);
    final a = _attempt;
    // Leaving while waiting for the PC: stop the attempt (its poll).
    if (a != null && (a.state == JoinState.sending || a.state == JoinState.waiting)) _s.abandonJoin(a);
    _attempt?.removeListener(_changed);
    _text.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (_attempt?.state == JoinState.done) Navigator.pop(context, true);
  }

  Future<void> _scan() async {
    final r = await (widget.scanner ?? _cameraScan)(context);
    // The scan screen cleared FLAG_SECURE; apply this screen's need again.
    _secure = false;
    if (!mounted) return;
    if (r != null && r.paste) {
      setState(() => _paste = true);
      return;
    }
    _applySecure();
    final v = r?.text;
    if (v == null || v.trim().isEmpty) return;
    _text.text = v.trim();
    await _go();
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_text.text.trim().isEmpty) {
      setState(() {
        _busy = false;
        _error = 'paste_empty';
      });
      return;
    }
    try {
      final b = await _s.confirmLicenceForLinking();
      if (b != SyncBlock.none && b != SyncBlock.paused) {
        if (mounted) setState(() => _block = b);
        return;
      }
      final a = await _s.startJoin(_text.text);
      a.addListener(_changed);
      if (mounted) setState(() => _attempt = a);
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message == 'pc_not_found' ? 'pc_not_found' : e.code);
    } on Object catch (e) {
      if (mounted) setState(() => _error = SyncIssues.classify(e, networkPresent: true));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _code(String code) => Semantics(
    label: AppLocalizations.of(context).linkCodeSemantics(code),
    excludeSemantics: true,
    child: _codeDigits(code),
  );

  Widget _codeDigits(String code) => Directionality(
    textDirection: TextDirection.ltr,
    child: Text(
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code,
      key: const ValueKey('join_code'),
      style: Theme.of(context).textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.bold,
        letterSpacing: 4,
      ),
    ),
  );

  List<Widget> _content(AppLocalizations l) {
    final a = _attempt;
    final block = _block;
    if (a == null) {
      // An unconfirmed licence is checked online by "continue" itself, so it
      // must not disable the buttons that run that check.
      final blocked = block != null &&
          block != SyncBlock.none &&
          block != SyncBlock.paused &&
          block != SyncBlock.licenceNeedsInternet;
      final big = Theme.of(context).textTheme.titleMedium;
      return [
        Text(l.joinStep1, style: big),
        const SizedBox(height: 6),
        Text(l.joinStep2, style: big),
        const SizedBox(height: 6),
        Text(l.joinStep3, style: big),
        const SizedBox(height: 16),
        if (block != null && block != SyncBlock.none && block != SyncBlock.paused)
          Text(
            block == SyncBlock.licenceNeeded
                ? l.joinNeedsLicence
                : block == SyncBlock.licenceNeedsInternet && _s.lastLicenceIssue != null
                ? l.syncErrorText(_s.lastLicenceIssue!)
                : l.syncBlockText(block),
            key: const ValueKey('join_blocked'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Text(l.joinCameraNote, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 12),
        SizedBox(
          height: 56,
          child: FilledButton.icon(
            key: const ValueKey('join_scan'),
            onPressed: _busy || blocked ? null : _scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(l.joinScan),
          ),
        ),
        const SizedBox(height: 8),
        if (!_paste)
          TextButton(
            key: const ValueKey('join_paste_toggle'),
            onPressed: () => setState(() => _paste = true),
            child: Text(l.joinPasteInstead),
          )
        else ...[
          TextField(
            key: const ValueKey('join_text'),
            controller: _text,
            minLines: 2,
            maxLines: 4,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: l.joinField, border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('join_continue'),
            onPressed: _busy || blocked ? null : _go,
            child: Text(l.joinContinue),
          ),
        ],
        const SizedBox(height: 8),
        Text(l.joinNeedsInternet, style: Theme.of(context).textTheme.bodySmall),
        Text(l.joinReplaceNote, style: Theme.of(context).textTheme.bodySmall),
        if (_busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
        if (_error != null) ...[
          const SizedBox(height: 8),
          SyncIssueView(_error!, service: _s, onChanged: _go, textKey: const ValueKey('join_error')),
        ],
      ];
    }
    switch (a.state) {
      case JoinState.sending:
      case JoinState.waiting:
        return [
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          Text(l.joinWaiting, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: () => _s.abandonJoin(a), child: Text(l.cancel)),
        ];
      case JoinState.confirm:
        return [
          Text(l.joinCompare, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Center(child: _code(a.code ?? '')),
          const SizedBox(height: 12),
          Text(l.joinReplaceNote, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('join_confirm'),
            onPressed: () => _s.confirmJoin(a),
            child: Text(l.joinConfirm),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('join_mismatch'),
            onPressed: () => _s.abandonJoin(a, mismatch: true),
            child: Text(l.joinMismatch),
          ),
        ];
      case JoinState.joining:
        return [
          Text(l.syncImportingNote, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ];
      case JoinState.done:
        return [Text(l.joinDone, textAlign: TextAlign.center)];
      case JoinState.failed:
        return [
          SyncIssueView(
            // The joining phone has no "New code" button: its own wording.
            (a.error ?? 'pairing_rejected') == 'qr_expired' ? 'qr_expired_join' : (a.error ?? 'pairing_rejected'),
            service: _s,
            textKey: const ValueKey('join_error'),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('join_retry'),
            onPressed: () => setState(() {
              a.removeListener(_changed);
              // A used or expired code cannot work again.
              if (const {'qr_expired', 'qr_used', 'code_mismatch'}.contains(a.error)) _text.clear();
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
        appBar: AppBar(title: Text(l.joinTitle)),
        body: ResponsiveCenter(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: _content(l),
          ),
        ),
      ),
      ),
    );
  }
}
