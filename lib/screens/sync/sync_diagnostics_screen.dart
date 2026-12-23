import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../localization/app_localizations.dart';
import '../../localization/sync_strings.dart';
import '../../sync/sync_diagnostics.dart';
import '../../sync/sync_service.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';
import 'sync_qr_scan_screen.dart';

/// Redacted sync diagnostics for support: shows the report and lets the
/// owner copy it or save it as a text file (SyncDiagnostics).
class SyncDiagnosticsScreen extends StatefulWidget {
  const SyncDiagnosticsScreen({super.key, this.service, this.deviceInfo, this.saveFile});
  final SyncService? service;

  /// Tests pass device info instead of the platform channel.
  final Map<String, String>? deviceInfo;

  /// Tests replace the system save dialog. Returns whether it was saved.
  final Future<bool> Function(String fileName, List<int> bytes)? saveFile;

  @override
  State<SyncDiagnosticsScreen> createState() => _SyncDiagnosticsScreenState();
}

class _SyncDiagnosticsScreenState extends State<SyncDiagnosticsScreen> {
  String? _report;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final r = await SyncDiagnostics.fullReport(service: widget.service, deviceInfo: widget.deviceInfo);
    if (mounted) setState(() => _report = r);
  }

  Future<bool> _systemSave(String name, List<int> bytes) async {
    final uri = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(bytes), type: FileType.any);
    return uri != null;
  }

  Future<void> _copy() async {
    final r = _report;
    if (r == null) return;
    await Clipboard.setData(ClipboardData(text: r));
    if (mounted) AppSnackBar.show(context, AppLocalizations.of(context).copied);
  }

  Future<void> _save() async {
    final r = _report;
    if (r == null) return;
    final l = AppLocalizations.of(context);
    final stamp = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    bool ok;
    try {
      ok = await (widget.saveFile ?? _systemSave)('waraqatak-sync-diagnostics-$stamp.txt', utf8.encode(r));
    } on Object {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      AppSnackBar.show(context, l.diagSaved, severity: AppSnackBarSeverity.success);
    } else {
      AppSnackBar.show(context, l.diagSaveFailed, severity: AppSnackBarSeverity.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final r = _report;
    return ScreenAccessGate(
      screenType: SyncDiagnosticsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l.diagTitle)),
        body: ResponsiveCenter(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(l.diagNote),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('diag_copy'),
                    onPressed: r == null ? null : _copy,
                    icon: const Icon(Icons.copy),
                    label: Text(l.diagCopy),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('diag_save'),
                    onPressed: r == null ? null : _save,
                    icon: const Icon(Icons.save_alt),
                    label: Text(l.diagSave),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('diag_camera_test'),
                    onPressed: () async {
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute(builder: (_) => const SyncQrScanScreen(testOnly: true)),
                      );
                      if (mounted) unawaited(_load());
                    },
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: Text(l.cameraTestTitle),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (r == null)
                const Center(child: CircularProgressIndicator())
              else
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: SelectableText(
                    r,
                    key: const ValueKey('diag_report'),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
