import 'package:flutter/material.dart';

import '../../localization/app_localizations.dart';
import '../../services/accounting/accountant_export_service.dart';
import '../../services/pdf_service.dart';
import '../../utils/error_utils.dart';
import '../../utils/format_utils.dart';
import '../../widgets/access/screen_access_gate.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/responsive.dart';

/// S3-14: accountant export pack (several CSV files shared together).
class AccountantExportScreen extends StatefulWidget {
  const AccountantExportScreen({super.key});

  @override
  State<AccountantExportScreen> createState() => _AccountantExportScreenState();
}

class _AccountantExportScreenState extends State<AccountantExportScreen> {
  late DateTimeRange _range;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _range = DateTimeRange(
      start: DateTime(now.year, 1, 1),
      end: DateTime(now.year, now.month, now.day),
    );
  }

  Future<void> _share() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final files = await AccountantExportService.build(
        from: _range.start,
        to: _range.end,
        l10n: l10n,
      );
      await PdfService.shareCsvFiles(files);
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: AccountantExportScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.accountantExportTitle)),
        body: ResponsiveCenter(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Text(l10n.accountantExportIntro),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${FormatUtils.formatDate(_range.start)} - '
                  '${FormatUtils.formatDate(_range.end)}',
                ),
                trailing: const Icon(Icons.date_range_outlined),
                onTap: () async {
                  final r = await showDateRangePicker(
                    context: context,
                    initialDateRange: _range,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (r != null) setState(() => _range = r);
                },
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _share,
                icon: const Icon(Icons.share_outlined),
                label: Text(l10n.accountantExportShare),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
