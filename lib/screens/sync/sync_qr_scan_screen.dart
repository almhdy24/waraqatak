import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../localization/app_localizations.dart';
import '../../localization/sync_strings.dart';
import '../../sync/camera_access.dart';
import '../../sync/invite_delivery.dart';
import '../../sync/lan_discovery.dart';
import '../../sync/scan_camera.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import '../../widgets/sync_widgets.dart';

typedef QrScanner = Future<QrScanResult?> Function(BuildContext context);

enum SyncScanMode { invitation, ticket }

/// What the scan screen returns.
class QrScanResult {
  const QrScanResult.text(String this.text) : paste = false, alternatives = false;
  const QrScanResult.paste() : text = null, paste = true, alternatives = false;
  const QrScanResult.alternatives() : text = null, paste = false, alternatives = true;
  final bool alternatives;
  final String? text;

  /// The owner chose to paste the link text instead.
  final bool paste;
}

/// Phases of the scan screen (also used by tests).
enum ScanPhase { checking, requesting, denied, permanentlyDenied, restricted, starting, running, noPreview, failed }

/// Scans the pairing QR shown on the PC (ANDROID_SYNC_NOTES.md "QR scanning").
///
/// * The runtime camera request fires here, after the first frame, every
///   time the screen opens without the permission; denied, permanently
///   denied (settings button) and restricted each get a plain Arabic panel.
/// * The camera starts only after the preview is in the tree, stops when
///   the app goes to the background and starts again on return (also after
///   coming back from the settings page).
/// * Never a blank screen: no preview within [noPreviewAfter] or a camera
///   error shows a help panel (causes, settings, retry, copy error code).
/// * Offers an image and the appropriate alternative for this direction.
/// * Shows no secret, so FLAG_SECURE is cleared here.
class SyncQrScanScreen extends StatefulWidget {
  const SyncQrScanScreen({
    super.key,
    this.camera,
    this.access,
    this.pickImagePath,
    this.testOnly = false,
    this.noPreviewAfter = const Duration(seconds: 5),
    this.mode = SyncScanMode.invitation,
  });

  final SyncScanMode mode;

  /// Tests pass fakes; the app uses mobile_scanner and the native channel.
  final ScanCamera Function()? camera;
  final CameraAccess? access;
  final Future<String?> Function()? pickImagePath;

  /// Diagnostics "Test camera": preview only, no fallbacks, no result.
  final bool testOnly;
  final Duration noPreviewAfter;

  @override
  State<SyncQrScanScreen> createState() => SyncQrScanScreenState();
}

class SyncQrScanScreenState extends State<SyncQrScanScreen> with WidgetsBindingObserver {
  late final ScanCamera _camera = (widget.camera ?? MobileScanCamera.new)();
  CameraAccess get _access => widget.access ?? CameraAccess.instance;
  StreamSubscription<String>? _sub;
  Timer? _watchdog;
  ScanPhase phase = ScanPhase.checking;
  String? _error;
  String? _imageMessage;
  bool _done = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A screen behind this one (join) may have set FLAG_SECURE; the scan
    // screen shows no secret and must not inherit it.
    SyncNet.instance.setSecure(false);
    _camera.status.addListener(_onCamera);
    _sub = _camera.detected.listen(_onDetected);
    unawaited(_access.log(widget.testOnly ? 'camera_test_open' : 'scan_open'));
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_begin()));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _watchdog?.cancel();
    _camera.status.removeListener(_onCamera);
    unawaited(_sub?.cancel());
    unawaited(_camera.dispose());
    super.dispose();
  }

  void _set(ScanPhase p) {
    if (!mounted) return;
    if (p != phase) {
      unawaited(_access.log('ui_${p.name.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}')}'));
    }
    setState(() => phase = p);
  }

  /// Checks the permission (asking once when it can be asked) and starts.
  /// [ask]: show the system permission dialog when it can be shown. Only
  /// when the owner opened the screen or pressed "allow"; never again by
  /// itself on returning from another app after a denial.
  Future<void> _begin({bool ask = true}) async {
    if (!mounted || _done) return;
    _set(ScanPhase.checking);
    final st = await _access.state();
    if (!mounted || _done) return;
    var perm = st.permission;
    if (ask && (perm == CameraPermission.denied || perm == CameraPermission.unknown)) {
      _set(ScanPhase.requesting);
      perm = await _access.request();
      if (!mounted) return;
    }
    unawaited(_access.log('perm_${perm.name.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}')}'));
    switch (perm) {
      case CameraPermission.granted:
        await _startCamera();
      case CameraPermission.permanentlyDenied:
        _set(ScanPhase.permanentlyDenied);
      case CameraPermission.restricted:
        _set(ScanPhase.restricted);
      case CameraPermission.denied:
      case CameraPermission.unknown:
        _set(ScanPhase.denied);
    }
  }

  Future<void> _startCamera() async {
    _error = null;
    _set(ScanPhase.starting);
    _watchdog?.cancel();
    _watchdog = Timer(widget.noPreviewAfter, () {
      if (phase == ScanPhase.starting) {
        unawaited(_access.recordError('no_preview'));
        _set(ScanPhase.noPreview);
      }
    });
    // The preview widget must be built before the camera starts.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _done || !_foreground) return;
    await _camera.start();
  }

  void _onCamera() {
    final s = _camera.status.value;
    switch (s.phase) {
      case ScanCameraPhase.running:
        // The owner opened the help panel: a late start must not replace it.
        if (phase == ScanPhase.noPreview || phase == ScanPhase.failed) return;
        _watchdog?.cancel();
        if (phase != ScanPhase.running) unawaited(_access.log('camera_started'));
        _set(ScanPhase.running);
      case ScanCameraPhase.failed:
        _watchdog?.cancel();
        _error = s.error ?? 'unknown';
        unawaited(_access.recordError(_error!));
        _set(ScanPhase.failed);
      case ScanCameraPhase.idle:
      case ScanCameraPhase.starting:
        break;
    }
  }

  /// Only a Waraqatak link code closes the screen (contract 6.5 prefix).
  static bool isLinkCode(String v) => v.trim().startsWith('WQS1');

  bool _accepts(String text) => widget.mode == SyncScanMode.ticket ? InviteDelivery.isTicket(text) : isLinkCode(text);

  void _onDetected(String v) {
    if (_done || widget.testOnly || !mounted) return;
    if (!_accepts(v)) {
      unawaited(_access.log('scan_not_link_code'));
      setState(() => _imageMessage = AppLocalizations.of(context).syncErrorText('not_link_code'));
      return;
    }
    _done = true;
    unawaited(_access.log('scan_detected'));
    Navigator.pop(context, QrScanResult.text(v));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_foreground) return;
        _foreground = true;
        // Back from the background or the settings page: check again.
        if (phase != ScanPhase.requesting) unawaited(_begin(ask: false));
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        // The permission dialog makes the app inactive: nothing runs yet.
        if (phase == ScanPhase.requesting || !_foreground) return;
        _foreground = false;
        _watchdog?.cancel();
        unawaited(_camera.stop());
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _retry() async {
    await _camera.stop();
    await _begin();
  }

  Future<void> _fromImage() async {
    setState(() => _imageMessage = null);
    String? path;
    try {
      path = await (widget.pickImagePath ?? _pickFromGallery)();
    } on Object {
      unawaited(_access.recordError('image_pick_failed'));
    }
    if (path == null || !mounted || _done) return;
    String? v;
    try {
      v = await _camera.analyzeImage(path);
    } on Object {
      unawaited(_access.recordError('image_decode_failed'));
    }
    if (!mounted || _done) return;
    if (v == null) {
      unawaited(_access.log('image_decode_none'));
      setState(() => _imageMessage = AppLocalizations.of(context).scanImageNone);
      return;
    }
    if (!_accepts(v)) {
      unawaited(_access.log('image_not_link_code'));
      setState(() => _imageMessage = AppLocalizations.of(context).syncErrorText('not_link_code'));
      return;
    }
    unawaited(_access.log('image_decode_ok'));
    _done = true;
    Navigator.pop(context, QrScanResult.text(v));
  }

  static Future<String?> _pickFromGallery() async =>
      (await ImagePicker().pickImage(source: ImageSource.gallery, requestFullMetadata: false))?.path;

  Future<void> _copyDetails() async {
    final st = await _access.state();
    final text =
        'camera: ${phase.name}, error: ${_error ?? '-'}, permission: ${st.permission.name}, '
        'cameras: ${st.cameras}, privacy switch: ${st.privacyToggle ? 'present' : 'absent'}';
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) AppSnackBar.show(context, AppLocalizations.of(context).copied);
  }

  Widget _panel(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String text,
    List<Widget> actions = const [],
    Widget? details,
  }) {
    return Container(
      key: key,
      color: Colors.black,
      padding: const EdgeInsets.all(24),
      alignment: Alignment.center,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white70, size: 56),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              text,
              textAlign: TextAlign.start,
              style: const TextStyle(color: Colors.white70, height: 1.5),
            ),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: actions),
            if (details != null) details,
          ],
        ),
      ),
    );
  }

  Widget _button(Key key, String label, IconData icon, VoidCallback onPressed, {bool primary = false}) => primary
      ? FilledButton.icon(key: key, style: syncPrimaryStyle, onPressed: onPressed, icon: Icon(icon), label: Text(label))
      : OutlinedButton.icon(
          key: key,
          style: OutlinedButton.styleFrom(foregroundColor: Colors.white, minimumSize: const Size(48, 48)),
          onPressed: onPressed,
          icon: Icon(icon),
          label: Text(label),
        );

  Widget _body(BuildContext context, AppLocalizations l) {
    final settings = _button(const ValueKey('scan_settings'), l.scanOpenSettings, Icons.settings, () async {
      final ok = await _access.openSettings();
      if (!ok && context.mounted) {
        AppSnackBar.show(context, l.scanSettingsFailed, severity: AppSnackBarSeverity.warning);
      }
    }, primary: phase == ScanPhase.permanentlyDenied);
    final retry = _button(
      const ValueKey('scan_retry'),
      l.scanRetry,
      Icons.refresh,
      _retry,
      primary: phase == ScanPhase.failed || phase == ScanPhase.noPreview,
    );
    final copy = _button(const ValueKey('scan_copy_details'), l.scanCopyDetails, Icons.copy, _copyDetails);
    switch (phase) {
      case ScanPhase.checking:
      case ScanPhase.requesting:
        return _loading(l.scanChecking);
      case ScanPhase.denied:
        return _panel(
          context,
          key: const ValueKey('scan_perm_denied'),
          icon: Icons.camera_alt_outlined,
          title: l.scanPermTitle,
          text: l.scanPermDenied,
          actions: [_button(const ValueKey('scan_allow'), l.scanAllow, Icons.camera_alt, _begin, primary: true)],
        );
      case ScanPhase.permanentlyDenied:
        return _panel(
          context,
          key: const ValueKey('scan_perm_permanent'),
          icon: Icons.no_photography_outlined,
          title: l.scanPermTitle,
          text: l.scanPermPermanent,
          actions: [settings, retry],
        );
      case ScanPhase.restricted:
        return _panel(
          context,
          key: const ValueKey('scan_perm_restricted'),
          icon: Icons.no_photography_outlined,
          title: l.scanHelpTitle,
          text: l.scanPermRestricted,
        );
      case ScanPhase.noPreview:
      case ScanPhase.failed:
        return _panel(
          context,
          key: const ValueKey('scan_help'),
          icon: Icons.videocam_off_outlined,
          title: l.scanHelpTitle,
          text: l.scanHelpCauses,
          actions: [retry, settings],
          details: ExpansionTile(
            title: Text(l.syncViewDetails),
            collapsedTextColor: Colors.white,
            textColor: Colors.white,
            collapsedIconColor: Colors.white,
            iconColor: Colors.white,
            children: [copy],
          ),
        );
      case ScanPhase.starting:
      case ScanPhase.running:
        return Stack(
          fit: StackFit.expand,
          children: [
            KeyedSubtree(key: const ValueKey('scan_preview'), child: _camera.preview(context)),
            if (phase == ScanPhase.starting) _loading(l.scanStarting),
            if (widget.testOnly && phase == ScanPhase.running)
              Align(
                alignment: Alignment.topCenter,
                child: Container(
                  key: const ValueKey('camera_test_ok'),
                  margin: const EdgeInsets.all(16),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(color: Colors.green.shade700, borderRadius: BorderRadius.circular(16)),
                  child: Text(l.cameraTestOk, style: const TextStyle(color: Colors.white)),
                ),
              ),
            if (!widget.testOnly)
              Align(
                alignment: Alignment.topCenter,
                child: TextButton(
                  key: const ValueKey('scan_no_preview'),
                  onPressed: () {
                    unawaited(_access.log('scan_help_opened'));
                    _watchdog?.cancel();
                    unawaited(_camera.stop());
                    _set(ScanPhase.noPreview);
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.black87,
                    minimumSize: const Size(48, 48),
                  ),
                  child: Text(l.scanNoPreview),
                ),
              ),
          ],
        );
    }
  }

  Widget _loading(String message) => Center(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white),
          ),
        ],
      ),
    ),
  );

  Widget _alternatives(AppLocalizations l) {
    final ticket = widget.mode == SyncScanMode.ticket;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (phase == ScanPhase.running) ...[
              Text(l.scanHint, style: const TextStyle(color: Colors.white)),
              const SizedBox(height: 4),
            ],
            Text(
              ticket ? l.scanTicketValidity : l.scanValidity,
              key: const ValueKey('scan_validity'),
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
            if (_imageMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _imageMessage!,
                key: const ValueKey('scan_image_none'),
                style: TextStyle(color: Colors.orange.shade200),
              ),
            ],
            const SizedBox(height: 8),
            _button(
              const ValueKey('scan_image'),
              l.scanFromImage,
              Icons.image_outlined,
              _fromImage,
              primary: phase == ScanPhase.restricted,
            ),
            const SizedBox(height: 8),
            _button(
              ticket ? const ValueKey('scan_ticket_alternatives') : const ValueKey('scan_paste'),
              ticket ? l.scanTicketAlternatives : l.scanPaste,
              ticket ? Icons.more_horiz : Icons.content_paste,
              () {
                _done = true;
                Navigator.pop(context, ticket ? const QrScanResult.alternatives() : const QrScanResult.paste());
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.testOnly ? l.cameraTestTitle : l.scanTitle),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => Column(
          children: [
            Expanded(child: _body(context, l)),
            if (!widget.testOnly)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.48),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: Breakpoints.content),
                    child: _alternatives(l),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
