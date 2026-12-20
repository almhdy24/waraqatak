# Analytics (app side)

Everything goes through the Elmahdi Cloud SDK (`CloudApp.track` and `reportCrash`) and shows up in the console under
Analytics and Crashes. There is no other route and no other key: the old direct route `/api/v1/analytics/v2/events` and
its `PA_INGEST_KEY` build define were removed in 1.6.2, and `test/guards/no_old_analytics_route_guard_test.dart` fails
if either returns.

## What the cloud accepts (read from `elmahdi-fresh`)

`POST .../apps/{app}/events` takes `{events: [names]}`: 1 to 25 names per call, each `^[a-z][a-z0-9_]{1,39}$`, **names
only** (no properties) and at most **40 distinct names per app per day**: past that the whole batch is refused
(`event_limit`, 429). The console shows daily counts per name.

## The fixed name list

`lib/services/analytics/usage_events.dart` is the only source. It has no dynamic part and a test caps it at 40 names.
It holds:

- app events (`first_open`, `app_opened`, `document_created_<type>`, `payment_recorded`, `product_saved`,
  `contact_saved`, `report_opened`, `pdf_shared`, `backup_*`, `paywall_viewed`, `activation_*`, `trial_started`, ...);
- `session_end`, sent when the app goes to the background;
- six one-time milestones `ms_onboarding_done`, `ms_first_item`, `ms_first_customer`, `ms_first_invoice`,
  `ms_first_payment`, `ms_first_report` (kept in `SharedPreferences` so each is sent once per install);
- `screen_home`, `screen_invoices`, `screen_customers`, `screen_products`, `screen_settings` for the five shell tabs.

No ids, free text, amounts, customer or product names, and no route strings are ever part of a name. Three older names
were dropped to make room (`screen_viewed`, `feature_used`, `error_report`).

## Consent

The Settings switch is the only gate (`AnalyticsService`). It defaults to off. With consent off nothing is queued or sent
(`AnalyticsService.trackUsage` and `track` return before the sink); turning it off calls the sink's `optOut`, which drops
the queue, and forgets the milestones. Crash reports follow the separate diagnostics setting.

## Queue

`CloudAnalyticsSink`: names are queued in memory (at most 200, the oldest dropped when full), sent 25 at a time, flushed
by a 30 second timer and when the app goes to the background (`UsageAnalytics`, a lifecycle observer). Names the sink does
not recognise are discarded. There is no background service. A queue lost when the process dies is accepted: these are
statistics, not records.

## Adding a name

1. Check the count in `UsageEvents.all`; it must stay at 40 or fewer. Remove one to add one.
2. Add it to `UsageEvents`, send it with `AnalyticsService.track` (an `AnalyticsEvent`) or `trackUsage`.
3. Extend `test/services/usage_analytics_test.dart`.

## Screens

`lib/services/analytics/v2/pa_screens.dart` still lists every screen (guard: `test/guards/analytics_screen_registry_guard_test.dart`)
so a new screen cannot be added without a name, but only the five shell tabs are reported.
