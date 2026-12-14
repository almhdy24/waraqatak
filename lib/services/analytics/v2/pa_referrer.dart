import 'pa_contract.dart';

/// Maps a raw Google Play install referrer (e.g.
/// `utm_source=google-play&utm_medium=organic`) to registered labels.
///
/// The raw string never leaves the device: only the three mapped labels do.
/// Missing or unmapped components become `unknown` (never `direct`).
abstract final class PaReferrer {
  static const Map<String, String> _sourceAliases = {
    'google-play': 'google_play',
    'google_play': 'google_play',
    'googleplay': 'google_play',
    'play': 'google_play',
    'play_store': 'google_play',
    'playstore': 'google_play',
    'google': 'google',
    'adwords': 'google',
    'facebook': 'facebook',
    'fb': 'facebook',
    'instagram': 'instagram',
    'ig': 'instagram',
    'whatsapp': 'whatsapp',
    'wa': 'whatsapp',
    'youtube': 'youtube',
    'yt': 'youtube',
    'website': 'website',
    'web': 'website',
    'site': 'website',
    'partner': 'partner',
    'referral': 'referral',
    'direct': 'direct',
  };

  static const Map<String, String> _mediumAliases = {
    'organic': 'organic',
    'cpc': 'paid',
    'ppc': 'paid',
    'paid': 'paid',
    'paidsocial': 'paid',
    'paid_social': 'paid',
    'display': 'paid',
    'social': 'social',
    'referral': 'referral',
    'direct': 'direct',
    'qr': 'qr',
    'qrcode': 'qr',
    'qr_code': 'qr',
  };

  /// Returns `{source, medium, campaign}`, every value registered.
  static Map<String, String> map(String? raw) {
    final params = <String, String>{};
    if (raw != null && raw.trim().isNotEmpty) {
      for (final part in raw.trim().split('&')) {
        final i = part.indexOf('=');
        if (i <= 0) continue;
        String key, value;
        try {
          key = Uri.decodeQueryComponent(part.substring(0, i));
          value = Uri.decodeQueryComponent(part.substring(i + 1));
        } catch (_) {
          continue;
        }
        params[key.trim().toLowerCase()] = value.trim().toLowerCase();
      }
    }
    var source = _sourceAliases[params['utm_source']] ?? 'unknown';
    var medium = _mediumAliases[params['utm_medium']] ?? 'unknown';
    // Google Ads click ids imply a paid Google click even without utm tags.
    if (params.containsKey('gclid')) {
      if (source == 'unknown') source = 'google';
      if (medium == 'unknown') medium = 'paid';
    }
    final rawCampaign = params['utm_campaign'];
    final campaign =
        rawCampaign != null && PaContract.campaigns.contains(rawCampaign)
        ? rawCampaign
        : 'unknown';
    return {'source': source, 'medium': medium, 'campaign': campaign};
  }
}
