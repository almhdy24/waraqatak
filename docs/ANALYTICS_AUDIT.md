> **Superseded in 1.6.2.** The v2 route, its ingest key and its queue were removed. See `docs/ANALYTICS.md`. The text below is kept as history.

# Analytics audit (app side), 2026-12-14

Scope: the Waraqatak Flutter app on branch `feat/analytics-v2`. The server is covered separately in `api-analytics/docs/ANALYTICS_AUDIT_API.md`. This audit comes from reading the code. Nothing was run on a device. Tags: **[verified]** means read in the code or covered by a test here; **[assumption]** means not checked at runtime.

## 1. What was tracked before v2

### 1.1 Legacy stream (vendored SDK `packages/almhdy_analytics` 1.3.0)

- Transport: `POST https://api.almhdy24.com/api/v1/analytics/events` with key `AnalyticsConfig.defaultProjectKey`. The queue is a JSON file with at most 500 events and drop-oldest. A flush timer runs **every 5 s** while the app runs, plus a flush when the app goes to the background. Retries use exponential backoff. HTTP 400/413/422 **drops the whole batch**. [verified]
- Envelope on every event: `installation_id` (`inst_…`, random), `session_id`, `platform`, `platform_version` (`Platform.operatingSystemVersion`), `app_version`, **`device_model`** (manufacturer + model), `locale`, `tz_offset_min`, `device_class`, optional `country`/`region` (never set by the app), `timestamp`. [verified]
- Facade: `lib/services/analytics/analytics_service.dart`. It holds a strict allowlist of 24 events and their property values, a forbidden-key list (amount, name, phone…), item/user count buckets and a per-session error cap of 20. In debug builds an invalid property throws. [verified]
- Events: `app_opened`, `screen_viewed` (5 shell tabs only), `document_created` (type, has_payment, item bucket), `document_cancelled`, `payment_recorded` (method category), `product_saved`, `contact_saved`, `stocktake_finalized`, `report_opened`, `pdf_shared`, `csv_exported/imported`, `backup_created/restored`, `paywall_viewed`/`feature_gate_shown`, `activation_started/result`, `trial_started`, `feature_used`, `multi_user_enabled`, `migration_result`, `error_caught`, `error_report`, plus SDK `first_open` (with the **raw** install referrer). [verified]
- `error_report` (from `recordError`: FlutterError, PlatformDispatcher, zone) sends the exception type, a **sanitized message**, a **sanitized stack trace**, the device model and the OS string. `ErrorSanitizer` masks numbers, emails, paths and similar data. [verified]
- Consent: one flag, `diagnosticsConsent`, defaults to **off**. It is set by the first-run notice (Agree / Not now) or by the Settings toggle «المساهمة في تحسين التطبيق», which needs `settings.manage` in multi-user mode. Events are dropped while a multi-user session is locked. [verified]
- Join: `installIdForJoin` sends the legacy installation id to the **licensing** server on trial claim and activation, but only with consent (commit 0c88a01). [verified]
- Guards and tests: `test/guards/analytics_guards_test.dart`, `test/services/analytics_{service,settings,instrumentation}_test.dart`, `test/services/error_sanitizer_test.dart`, `test/widgets/analytics_notice_test.dart`, and the SDK package tests. All the app-side tests pass locally. [verified]

### 1.2 Gaps against the Analytics v2 brief (before this branch)

- No dwell time, previous screen, bounce or exit data. Screen views covered only the 5 shell tabs.
- No sessions with a duration, no funnel milestones, no flow start/complete/abandon, and no friction events (search without results, empty states, validation, repeated navigation).
- No per-event server outcomes. A rejected event inside a batch made the SDK drop the whole batch, including fresh events.
- The raw referrer was sent instead of locally mapped labels.
- No guard that forces a new screen to have an analytics name.

## 2. Accuracy risks

| Risk | Where | Effect | Mitigation in v2 |
|---|---|---|---|
| Double counting on retry | network retries | same event stored twice | UUID `event_id` per event, kept across retries; the server dedupes (first wins) |
| Partial ack resent | batch with a deferred or rejected item | duplicates, or lost fresh events | only the deferred items stay queued; accepted, duplicate and rejected items are removed (`PaUploader._applyResults`, tested) |
| Reinstall / cleared data | new install_id | one person counted as 2 installs | not fixable without a device id (intentional); documented in ANALYTICS.md |
| Opt-out then opt-in | install_id deleted on opt-out | counts as a new install | intentional (unlinkability); rare |
| v2 rollout to existing users | first_open and milestones fire after the update | install and new-active spike on rollout day; funnel "new installs" include upgraders | read funnels starting a few days after release; [assumption] the server has no "upgrade" flag (see mismatches) |
| Existing users hit milestones late | e.g. first_invoice_saved months after install | milestone dates mean "first since v2", not "ever" | same as above |
| Offline events | queue up to 30 days | server counts on **arrival** day (receipt time) | events older than 30 days are dropped locally |
| Clock skew | device clock wrong | ts is diagnostic only; the server clamps it and sets a flag | ts is sent unchanged (UTC, ms, `Z`) |
| Timezone | reports use Africa/Khartoum days | a user's evening can land on another server day | none needed (receipt time, server TZ) |
| Debug/test traffic | debug builds, CI, widget tests | polluted data | debug builds send `debug:true` (the server discards the batch); tests: `FLUTTER_TEST` disables v2; no key in builds without `--dart-define` |
| Bots / copied key | the embedded key can be copied | fake installs | server-side quotas (per install/key/day); key rotation; [assumption] low risk for an offline B2B app |
| Session split by short app switches | share sheet, camera, printing | inflated sessions, bounces | 5 min grace: background shorter than that resumes the same session and view |
| Process killed in the background | no session_end | server infers the exit after 30 min | pending session persisted on pause and ended at next start with its real time and duration |
| Process killed in the foreground (crash) | last view and session_end lost | exit inferred by the server | accepted |
| Coarse server screen labels | 16 labels | e.g. all reports become `reports`; POS and invoice form are both `invoice_editor` | local `id` per screen kept for when labels are added; see mismatches |
| Legacy and v2 in parallel | two streams | totals differ between dashboards | v2 is the reference for product questions; retire legacy events once v2 is live |

## 3. Privacy risks

| Item | Severity | Status |
|---|---|---|
| Legacy `error_report` sends a sanitized message and stack trace (could carry user text the sanitizer misses) | P1 | unchanged (legacy, consent-gated); v2 sends only an error **code** |
| Legacy envelope sends `device_model` and `platform_version` (kernel string) | P2 | unchanged; v2 sends only device class and the Android release number |
| Legacy first_open sends the **raw** Play install referrer (can contain gclid or other campaign parameters) | P1 | fixed (D-AN2-12): legacy no longer sends first_open; v2 maps the referrer locally to source/medium/campaign |
| Legacy installation id sent to the licensing server (joins analytics with a license key) | P1 | kept (licensing off-limits); v2 install_id is separate and never leaves the v2 stream |
| Legacy `optOut()` is called on every start for users who never consented; it POSTs to `/analytics/opt-out` | P2 [assumption: not checked at runtime whether the empty key short-circuits] | reported, not changed (SDK) |
| Legacy flush timer every 5 s | battery (P2) | unchanged; v2 checks every 90 s and only sends when something is queued |
| v2 install id | pseudonymous | random UUIDv4, never derived from the device, license or account; deleted on opt-out |
| v2 content | none | only registry labels, booleans, buckets and integers (`PaContract.isValidEvent` checks every event before it is queued; tests reject extra keys such as `amount` or `name`) |
| Locale | low | app language only (`ar`/`en`), no region |

## 4. What v2 adds (this branch)

See `docs/ANALYTICS.md`. In short: `lib/services/analytics/v2/` contains the contract registry, the queue and uploader, the referrer mapping, the screen registry and the facade. It is behind the same consent flag, and turning consent off deletes the queue, the pending session, the milestones and the install id. One `PaNavigatorObserver` reports screens through `PaScreens.registry`, which has one entry per `ScreenAccessPolicy` screen, enforced by a guard test.
