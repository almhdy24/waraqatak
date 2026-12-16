import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../localization/app_localizations.dart';
import '../widgets/app_snackbar.dart';

class UrlLauncherUtils {
  static Future<void> launch(
    BuildContext context,
    String url, {
    bool external = true,
  }) async {
    await launchUri(context, Uri.parse(url), external: external);
  }

  static Future<void> launchUri(
    BuildContext context,
    Uri uri, {
    bool external = true,
  }) async {
    try {
      if (!await canLaunchUrl(uri)) {
        if (context.mounted) _showError(context);
        return;
      }
      final opened = await launchUrl(
        uri,
        mode: external
            ? LaunchMode.externalApplication
            : LaunchMode.platformDefault,
      );
      if (!opened && context.mounted) _showError(context);
    } catch (_) {
      if (context.mounted) _showError(context);
    }
  }

  static void _showError(BuildContext context) {
    AppSnackBar.show(
      context,
      AppLocalizations.of(context).linkOpenFailed,
      severity: AppSnackBarSeverity.error,
    );
  }
}
