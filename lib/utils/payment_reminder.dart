import 'package:url_launcher/url_launcher.dart';

import '../services/pdf_service.dart';
import 'phone_utils.dart';

/// Sends a payment reminder text: WhatsApp chat with the contact when the
/// phone number is usable, otherwise the system share sheet. Shared by the
/// aging report and the customer detail screen (UX-1 C-03) so the wording
/// and fallback stay the same.
class PaymentReminder {
  PaymentReminder._();

  /// Test seams.
  static Future<bool> Function(Uri uri) launcher = _launchExternal;
  static Future<void> Function(String text) share = _shareText;

  static Uri? whatsAppUri(String? phone, String text) {
    final normalized = normalizeSudanPhone(phone);
    if (normalized == null) return null;
    return Uri.parse(
      'https://wa.me/$normalized?text=${Uri.encodeComponent(text)}',
    );
  }

  static Future<void> send({required String text, String? phone}) async {
    final uri = whatsAppUri(phone, text);
    if (uri != null) {
      try {
        if (await launcher(uri)) return;
      } catch (_) {
        // WhatsApp not available: fall back to the share sheet below.
      }
    }
    await share(text);
  }

  static Future<bool> _launchExternal(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  static Future<void> _shareText(String text) =>
      PdfService.shareText(text: text);
}
