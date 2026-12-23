import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../localization/app_localizations.dart';
import '../localization/sync_strings.dart';
import '../sync/sync_issue.dart';
import '../sync/sync_service.dart';
import 'access/sensitive_action_gate.dart';
import 'app_snackbar.dart';
import 'sync_presentation.dart';

const syncPrimaryStyle = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(52, 52)));

const syncSecondaryStyle = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(48, 48)));

/// Keep the instructions alongside the linking controls on wide tablets.
Widget syncLinkLayout(BuildContext context, {required List<Widget> instructions, required List<Widget> controls}) {
  Widget section(List<Widget> children) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

  if (MediaQuery.sizeOf(context).width < 900) {
    return section([...instructions, const SizedBox(height: 16), ...controls]);
  }
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: section(instructions)),
      const SizedBox(width: 24),
      Expanded(child: section(controls)),
    ],
  );
}

/// «تجريبي / Beta» label for sync titles and entries (owner decision: sync
/// is a beta feature).
class SyncBetaBadge extends StatelessWidget {
  const SyncBetaBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('sync_beta_badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        AppLocalizations.of(context).syncBetaBadge,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onTertiaryContainer),
      ),
    );
  }
}

/// A sync title with the Beta label beside it.
Widget syncBetaTitle(String title) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Flexible(child: Text(title, overflow: TextOverflow.ellipsis)),
    const SizedBox(width: 8),
    const SyncBetaBadge(),
  ],
);

Future<bool> confirmSyncUnlink(BuildContext context, String name) {
  final l = AppLocalizations.of(context);
  return SensitiveActionGate.confirmOrReauthenticate(
    context,
    title: l.unlinkConfirmTitle(name),
    message: l.unlinkExplain,
    confirmLabel: l.unlinkDevice,
    cancelLabel: l.cancel,
    isDestructive: true,
    requireOwner: true,
  );
}

Widget verificationDigits(BuildContext context, String code, Key textKey) => Semantics(
  label: AppLocalizations.of(context).linkCodeSemantics(code),
  excludeSemantics: true,
  child: FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code,
      key: textKey,
      textDirection: TextDirection.ltr,
      style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.bold, letterSpacing: 4),
    ),
  ),
);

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
      label: AppLocalizations.of(context).linkQrSemantics,
      image: true,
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

/// Uses the home headline, without fetching a roster from the toolbar.
class SyncStatusChip extends StatelessWidget {
  const SyncStatusChip({super.key, required this.onOpen, this.notifier});
  final Future<void> Function(Widget) onOpen;
  final ValueNotifier<SyncStatus>? notifier;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: notifier ?? SyncService.instance.status,
      builder: (context, s, _) {
        if (SyncPresentation.isSetup(s)) return const SizedBox.shrink();
        final l = AppLocalizations.of(context);
        final service = notifier == null ? SyncService.instance : null;
        final presentation = SyncPresentation.resolve(
          s,
          lastFlagsIssue: service?.lastFlagsIssue,
          lastLicenceIssue: service?.lastLicenceIssue,
        );
        final headline = presentation.headline;
        final text = headline.text(l);
        return Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: Tooltip(
            message: presentation.explanation(l) ?? text,
            child: ActionChip(
              key: const ValueKey('sync_status_chip'),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              avatar: Badge(
                backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                isLabelVisible: s.conflicts > 0,
                label: Text('${s.conflicts}'),
                child: Icon(headline.icon, size: 18, color: headline.color(context)),
              ),
              label: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.36),
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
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
  const SyncIssueView(
    this.code, {
    super.key,
    this.service,
    this.onChanged,
    this.textKey,
    this.message,
    this.mobilePrimary = false,
    this.showMobileAction = true,
  });
  final String code;
  final SyncService? service;
  final VoidCallback? onChanged;
  final Key? textKey;
  final String? message;
  final bool mobilePrimary;
  final bool showMobileAction;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final s = service ?? SyncService.instance;
    final scheme = Theme.of(context).colorScheme;
    final serious = SyncPresentation.serious(code);
    final headline = SyncPresentation.issueHeadline(code);
    Future<void> enableMobileData() async {
      await s.setMobileDataAllowed(true);
      if (context.mounted) onChanged?.call();
      unawaited(s.syncNow());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          message ?? l.syncErrorText(code),
          key: textKey,
          style: TextStyle(
            color: serious
                ? scheme.error
                : headline == SyncHeadline.attention
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
        if (code == SyncIssues.mobileDataOff && showMobileAction && mobilePrimary)
          FilledButton.icon(
            key: const ValueKey('issue_enable_mobile_data'),
            style: syncPrimaryStyle,
            onPressed: enableMobileData,
            icon: const Icon(Icons.signal_cellular_alt),
            label: Text(l.mobileDataEnable),
          ),
        Wrap(
          spacing: 8,
          children: [
            if (code == SyncIssues.mobileDataOff && showMobileAction && !mobilePrimary)
              TextButton.icon(
                key: const ValueKey('issue_enable_mobile_data'),
                style: syncSecondaryStyle,
                onPressed: enableMobileData,
                icon: const Icon(Icons.signal_cellular_alt),
                label: Text(l.mobileDataEnable),
              ),
            TextButton.icon(
              key: const ValueKey('issue_copy'),
              style: syncSecondaryStyle,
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
