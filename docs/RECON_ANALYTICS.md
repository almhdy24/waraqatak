# RECON — waraqatak (branch feat/analytics-sdk, 2026-12-05)

- Analytics is ALREADY integrated: `lib/services/analytics/analytics_service.dart` (816 lines; consent, allowlists for screens/doc types/reasons, forbidden-keys list, per-session error cap, consent migration), `lib/core/analytics/analytics_config.dart`, `lib/widgets/analytics_notice_dialog.dart`, hooks in main/backup/pdf/csv/activation widgets.
- SDK is vendored at `packages/almhdy_analytics` (VENDORED_FROM.txt) — must be re-synced after SDK upgrade.
- Activation/trial: `lib/services/activation_service.dart` uses `packages/elmahdi_pay_flutter` (`_sdk.public.activateLicense`, trial claim ~L408). No analytics install_id is sent.
- Gaps: no install referrer / first_open referrer, no install_id on activation/trial, opt-out toggle exists (settings_screen) — verify wiring, event set vs mission list.
- Guards: `tool/check_play_compliance.sh`.
