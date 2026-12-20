import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../localization/app_localizations.dart';
import '../localization/cloud_strings.dart';
import '../services/activation_service.dart';
import 'app_snackbar.dart';

/// "Copy my device fingerprint": the 64-character hash the licence server
/// uses for hardware binding. The owner pastes it when issuing a pinned licence.
class DeviceFingerprintTile extends StatelessWidget {
  /// Replaceable in tests.
  final Future<String?> Function() reader;

  const DeviceFingerprintTile({super.key, this.reader = ActivationService.deviceFingerprint});

  Future<void> _copy(BuildContext context) async {
    final l = AppLocalizations.of(context);
    final value = await reader();
    if (value == null) {
      if (context.mounted) AppSnackBar.show(context, l.fingerprintUnavailable, severity: AppSnackBarSeverity.warning);
      return;
    }
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) AppSnackBar.show(context, l.fingerprintCopied);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Card(
      elevation: 0,
      child: ListTile(
        leading: const Icon(Icons.fingerprint),
        title: Text(l.fingerprintCopy),
        subtitle: Text(l.fingerprintHelp),
        onTap: () => _copy(context),
      ),
    );
  }
}
