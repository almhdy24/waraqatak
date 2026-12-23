import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../localization/app_localizations.dart';
import '../localization/sync_strings.dart';
import '../sync/sync_issue.dart';
import '../sync/sync_service.dart';
import 'app_snackbar.dart';

/// A QR code drawn from [data] (black on white, quiet zone included).
class SyncQr extends StatelessWidget {
  const SyncQr({super.key, required this.data, this.size = 240});
  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    final image = QrImage(
      QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M),
    );
    return Semantics(
      label: AppLocalizations.of(context).linkStep2,
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.all(12),
        child: CustomPaint(
          size: Size.square(size),
          painter: _QrPainter(image),
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.width / n;
    final paint = Paint()..color = Colors.black;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell + 0.3, cell + 0.3), paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}

/// Status chip in the toolbar (contract 12): local network, internet,
/// offline, paused or needs attention. Hidden while sync is off.
class SyncStatusChip extends StatelessWidget {
  const SyncStatusChip({super.key, required this.onOpen, this.notifier});
  final Future<void> Function(Widget) onOpen;
  final ValueNotifier<SyncStatus>? notifier;

  static (IconData, String) describe(AppLocalizations l, SyncLink link) => switch (link) {
    SyncLink.local => (Icons.wifi, l.syncStatusLocal),
    SyncLink.internet => (Icons.cloud_done_outlined, l.syncStatusInternet),
    SyncLink.offline => (Icons.cloud_off_outlined, l.syncStatusOffline),
    SyncLink.paused => (Icons.pause_circle_outline, l.syncStatusPaused),
    SyncLink.syncing => (Icons.sync, l.syncStatusSyncing),
    SyncLink.attention => (Icons.error_outline, l.syncStatusAttention),
    SyncLink.off => (Icons.sync_disabled, ''),
  };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: notifier ?? SyncService.instance.status,
      builder: (context, s, _) {
        if (!s.linked || s.link == SyncLink.off) return const SizedBox.shrink();
        final l = AppLocalizations.of(context);
        final (icon, text) = describe(l, s.link);
        final warn = s.link == SyncLink.attention || s.error != null;
        return Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: Tooltip(
            message: s.error != null ? l.syncErrorText(s.error!) : text,
            child: ActionChip(
              key: const ValueKey('sync_status_chip'),
              avatar: Badge(
                isLabelVisible: s.conflicts > 0,
                label: Text('${s.conflicts}'),
                child: Icon(icon, size: 18, color: warn ? Theme.of(context).colorScheme.error : null),
              ),
              label: Text(text),
              onPressed: () => onOpen(const SyncHomeRoute()),
            ),
          ),
        );
      },
    );
  }
}

/// Indirection so the toolbar can open the sync screen without importing
/// screens (widgets must not depend on screens). Replaced at startup.
class SyncHomeRoute extends StatelessWidget {
  const SyncHomeRoute({super.key});

  /// Builds the sync home screen; set by the screens library.
  static Widget Function()? builder;

  @override
  Widget build(BuildContext context) => builder?.call() ?? const SizedBox.shrink();
}

/// Shown on admin-only pages (fixed assets, bank reconciliation) of a
/// linked device that is not the main one (contract 5.6).
class SyncReadOnlyBanner extends StatelessWidget {
  const SyncReadOnlyBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.secondaryContainer,
      child: ListTile(
        leading: const Icon(Icons.lock_outline),
        title: Text(AppLocalizations.of(context).adminOnlyReadOnly),
      ),
    );
  }
}

/// "The phone cannot find the PC": same Wi-Fi, guest networks keep devices
/// apart, the internet takes over otherwise (contract 7.2, 12).
Future<void> showLanHelp(BuildContext context) {
  final l = AppLocalizations.of(context);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.lanHelpTitle),
      content: SingleChildScrollView(
        child: Text(l.lanHelpSteps, key: const ValueKey('lan_help_steps')),
      ),
      actions: [
        TextButton(autofocus: true, onPressed: () => Navigator.pop(ctx), child: Text(l.close)),
      ],
    ),
  );
}

/// A sync connection problem: its plain message, "copy details" (redacted:
/// codes, statuses, times; SyncService.issueDetails) and, for the mobile
/// data guard, a one-tap switch to allow sync over mobile data.
class SyncIssueView extends StatelessWidget {
  const SyncIssueView(this.code, {super.key, this.service, this.onChanged, this.textKey});
  final String code;
  final SyncService? service;
  final VoidCallback? onChanged;
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final s = service ?? SyncService.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.syncErrorText(code), key: textKey, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        Wrap(
          spacing: 8,
          children: [
            if (code == SyncIssues.mobileDataOff)
              TextButton.icon(
                key: const ValueKey('issue_enable_mobile_data'),
                onPressed: () async {
                  await s.setMobileDataAllowed(true);
                  if (context.mounted) onChanged?.call();
                  unawaited(s.syncNow());
                },
                icon: const Icon(Icons.signal_cellular_alt),
                label: Text(l.mobileDataEnable),
              ),
            TextButton.icon(
              key: const ValueKey('issue_copy'),
              onPressed: () async {
                final text = await s.issueDetails(code);
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) AppSnackBar.show(context, l.copied);
              },
              icon: const Icon(Icons.copy, size: 18),
              label: Text(l.issueCopyDetails),
            ),
          ],
        ),
      ],
    );
  }
}
