import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';
import '../services/forecast_service.dart';
import '../services/label_pdf_service.dart';
import '../services/onboarding_service.dart';
import '../services/pdf/pdf_font_data.dart';
import '../utils/error_utils.dart';
import '../utils/format_utils.dart';
import '../widgets/access/screen_access_gate.dart';
import '../widgets/app_error_state.dart';
import '../widgets/app_loading_view.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';
import '../services/analytics/v2/product_analytics.dart';

/// S4-13: getting-started checklist, days-of-stock forecast and barcode
/// labels (read-only; services hold the logic).
class InsightsScreen extends StatefulWidget {
  const InsightsScreen({super.key});

  @override
  State<InsightsScreen> createState() => _InsightsScreenState();
}

class _InsightsScreenState extends State<InsightsScreen> {
  Map<String, bool> _steps = const {};
  List<StockForecast> _forecast = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await OnboardingService.status();
      final f = await ForecastService.forecast();
      if (!mounted) return;
      setState(() {
        _steps = s;
        _forecast = f.where((x) => x.daysOfStock != null).take(30).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = ErrorUtils.getFriendlyErrorMessage(
          e,
          l10n: AppLocalizations.of(context),
        );
      });
    }
  }

  Future<void> _labels() async {
    final l10n = AppLocalizations.of(context);
    try {
      final products = await DatabaseHelper.instance.getAllProducts(
        type: Product.typeProduct,
      );
      final (regular, _) = await PdfFontData.load();
      final bytes = await LabelPdfService.build(
        products,
        font: pw.Font.ttf(regular),
      );
      await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'labels');
      ProductAnalytics.instance.feature(PaFeature.print);
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(
          context,
          ErrorUtils.getFriendlyErrorMessage(e, l10n: l10n),
          severity: AppSnackBarSeverity.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ScreenAccessGate(
      screenType: InsightsScreen,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.insightsTitle)),
        body: ResponsiveCenter(
          child: _loading
              ? const AppLoadingView()
              : _error != null
              ? AppErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Text(
                      l10n.gettingStarted,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final k in OnboardingService.steps)
                      CheckboxListTile(
                        dense: true,
                        value: _steps[k] ?? false,
                        onChanged: null,
                        title: Text(l10n.onboardingStep(k)),
                      ),
                    const Divider(),
                    FilledButton.tonalIcon(
                      onPressed: _labels,
                      icon: const Icon(Icons.qr_code_2),
                      label: Text(l10n.printBarcodeLabels),
                    ),
                    const Divider(),
                    Text(
                      l10n.stockForecast,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    for (final f in _forecast)
                      ListTile(
                        dense: true,
                        title: Text(f.name),
                        subtitle: Text(
                          '${l10n.daysOfStockLabel}: ${FormatUtils.formatQuantity(f.daysOfStock!.floor())}',
                        ),
                        trailing: Text(
                          '${l10n.suggestedOrderLabel}: ${FormatUtils.formatQuantity(f.suggestedOrder.ceil())}',
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
