# Product analytics v2 (app side)

Code: `lib/services/analytics/v2/`. Server contract: `api-analytics/docs/ANALYTICS_API.md`, plus the authoritative registry `app/Config/ProductAnalytics.php` and `EventContract.php`. Audit: `docs/ANALYTICS_AUDIT.md`.

## Privacy statement

- The only identifier is a random UUIDv4 install id. It is created on the device when analytics starts and deleted when the user turns analytics off. It is not derived from the device, the Android ID, the license, the account or the phone number. It is never sent to the licensing server.
- No names, phone numbers, amounts, quantities, document or customer content, search text, field values, file names, links, raw referrers, messages or stack traces are sent. Every value is a fixed label from the registry, a boolean, a bucket or a small integer (a session duration in seconds).
- Device data is limited to the device class (phone/tablet), the OS (android), the OS release number, the app version and build, and the app language (`ar`/`en`, no region).
- Collection runs only while the Settings toggle «المساهمة في تحسين التطبيق» is on (the same consent as before; it defaults to off until the first-run notice is accepted). Turning it off stops all sending at once and deletes unsent events, the pending session, the milestones and the install id.
- Debug builds mark batches `debug:true`, so the server discards them. Unit and widget tests never send anything.

## Wire format

`POST {PA_BASE_URL}/api/v1/analytics/v2/events`, header `X-Project-Key: <PA_INGEST_KEY>`, no Origin header. The body is `{"schema_version":1,"debug":false,"test":false,"events":[...]}` with 1 to 50 events and at most about 60 KB.

Each event has these fields: `event`, `event_id` (UUIDv4, the same across retries), `session_id`, `install_id`, `ts` (UTC, `YYYY-MM-DDTHH:MM:SS.mmmZ`), `app_version` (e.g. `1.5.0`), `build` (`33`), `locale` (`ar`/`en`), `device_class`, `os`, `os_version` (Android release, `0` if unknown), and `properties` (left out when empty).

**Build configuration.** v2 is off unless the release build passes `--dart-define=PA_INGEST_KEY=ak_…` (the key of the dedicated Waraqatak v2 project). `PA_BASE_URL` is optional and defaults to `https://api.almhdy24.com`.

## Event dictionary

| Event | Properties | Fired when |
|---|---|---|
| session_start | none | app start with consent; foreground after more than 5 min in the background |
| session_end | duration_seconds (foreground time, ≤ 86400) | background longer than 5 min (sent at the next start/resume with the time the app went away) |
| first_open | source, medium, campaign (mapped labels) | once per install id, after reading the Play install referrer (5 s timeout) |
| screen_view | screen, previous_screen (nullable), dwell_bucket, quick_bounce | when a screen is left (dwell known), before session_end |
| onboarding_done | none | business setup saved (first time) |
| first_item_created | none | first new product saved |
| first_customer_created | none | first new customer saved (not suppliers) |
| first_invoice_saved | none | first invoice saved |
| first_payment_saved | none | first payment: invoice paid at save, receipt, or recorded payment |
| first_report_viewed | none | first report opened from Reports |
| trial_started | none | trial claim returned `eligible` |
| activation_succeeded | none | activation result ok |
| feature_used | name | see the feature list below |
| flow_started / flow_completed / flow_abandoned | flow, step, screen | a create form opens / its save succeeds / it is closed without saving (or the session ends) |
| validation_error | field, screen | a save is refused for a known field (invoice: `item`, `customer`) |
| search_no_result | screen | an empty state is shown while the screen's search box has text (once per view) |
| empty_state_seen | screen | an `AppEmptyState` is shown (once per view) |
| error | code, screen? | non-fatal error, code only, at most 20 per session |
| back_and_forth | screen, previous_screen | screens A→B→A→B within 20 s (once per episode) |

**Milestones** go out at most once per install id. The sent set is stored in prefs `pa_milestones`.

**Features** (`PaFeature`). These send a label: share PDF (`pdf_export`, every PDF share goes through `PdfService._sharePdfBytes`), print (`printing`, every `Printing.layoutPdf` site), backup, restore, search (first query in a search bar per view) and reports. These are local only until the server registers a label: barcode_scan, import, export, filters, shifts, cheques. For those the call is a no-op. Screen-based features are declared on the screen entry (`PaScreen.feature`).

**Flows.** `create_invoice` (invoice form, POS), `create_document` (quotation, purchase, custom document), `create_item` (new product only), `create_customer` (new customer only), `save_payment` (voucher screen), `onboarding` (business setup, until onboarding_done), `activate` (activation screen). Steps used: `start`, `save` (a validation error happened), `done`.

**Error codes.** Legacy `recordError` maps to `unknown`. `error_caught` maps by kind or area to `network`, `timeout`, `storage`, `export_failed`, `activation_failed` or `save_failed`. A failed activation maps to `network` or `activation_failed`.

**Dwell buckets** (lower bound inclusive): `lt_2s`, `2_5s`, `5_15s`, `15_30s`, `30_60s`, `60_120s`, `120_300s`, `gte_300s`. `quick_bounce` is true exactly for `lt_2s`.

**Referrer mapping** (`PaReferrer`). `utm_source`, `utm_medium` and `utm_campaign` are parsed locally and mapped independently. A missing or unknown value becomes `unknown`, never `direct`. `gclid` implies google/paid. Campaigns are sent only if listed in `PaContract.campaigns` (today only `unknown`), because an unconfigured slug would get the whole first_open rejected.

## Reliability

- The queue is a file (`<app support>/product_analytics/queue.json`) written atomically. It holds at most 1000 events or 400 KB, drops the oldest first, and drops events older than 30 days. Queued events survive restarts.
- Upload happens at start, when 20 events are queued, every 90 s while in the foreground and something is queued, and when the app goes to the background. Only one upload runs at a time. Nothing blocks the UI.
- Per-event outcomes (HTTP 200): `accepted`, `duplicate` and `rejected` are removed. `deferred`, and any item without a result, stays queued with its original id and ts. An item is dropped after 8 such attempts. A response without `results` acknowledges the whole batch (older server, debug).
- HTTP 429: nothing is removed. The client waits for `Retry-After`, capped at 26 h, which covers the new-install limit that lasts until Khartoum midnight. The wait is persisted across restarts.
- HTTP 413/400/422: the batch is halved. A single event that still fails is dropped as poison.
- HTTP 401/403/415: uploading stops until the next start; the queue is kept.
- 5xx, timeout or offline: exponential backoff from 30 s up to 1 h, with jitter.

## How to add a screen

1. Add the screen to `ScreenAccessPolicy.manifest` (this was already required).
2. Add one line to `PaScreens.registry` in `pa_screens.dart`. Give it a unique snake-case `id` and, if the server has a matching label, `wire:`. Add `flow:` for a create form and `feature:` if opening the screen counts as using a feature.
3. `test/guards/analytics_screen_registry_guard_test.dart` fails until steps 1 and 2 are done. It also checks that wire labels are in the registry and that ids are unique.

Screens need no code of their own. `PaNavigatorObserver` (in `MaterialApp.navigatorObservers`) finds the screen widget in the pushed route. `MainShell` tabs report through `shellTabSelected`.

## How to add an event or label

1. Agree the label or event with the server owner and add it to `app/Config/ProductAnalytics.php` (and `EventContract.php` for a new event). Deploy the server **first**.
2. Add it to `PaContract` in the app. Labels that exist only in the app are rejected per event and lost.
3. Call it through the facade (`ProductAnalytics.instance.feature(...)`, `.milestone(...)`, `.validationError('field')`, `.error('code')`) with a literal value. The registry guard checks that literals are registered.
4. Add a test in `test/services/product_analytics_v2_test.dart`.

## Reading the scorecard (server dashboard)

- Views = screen_view count. Unique users = distinct installs.
- Average dwell = the sum of bucket midpoints (lt_2s=1, 2_5s=4, 5_15s=10, 15_30s=23, 30_60s=45, 60_120s=90, 120_300s=210, gte_300s=300) divided by views.
- B (bounce) = quick bounces ÷ views. X (exit) = last views of sessions ÷ views. E (error rate) = error and validation_error events tagged with the screen ÷ views. F (completion) = matched flow completions ÷ starts on that screen.
- Score: `P = 35(1−B) + 25(1−min(E,1)) + 15(1−X)`. With flow starts the score is `P + 25F`; without them it is `100P/75`.
- Funnel: new installs → first_open → onboarding_done → first_item_created → first_customer_created → first_invoice_saved → first_payment_saved → first_report_viewed, in order. Drop-off = lost ÷ previous step.
- Retention D1/D7/D30 = installs of a cohort day with a session_start exactly N Khartoum days later.
- Caveats: days are server **receipt** days (Africa/Khartoum), and offline events count when they arrive. Coarse labels merge screens (all reports → `reports`; POS and invoice form → `invoice_editor`). The rollout of v2 to existing users creates a one-time spike of installs and milestones. Low volumes make rates noisy, so check the view counts before reading a score as a defect.
