# Changelog

All notable changes to the AlmHdy Analytics Flutter SDK will be documented in this file.

## [1.3.0] - 2026-12-05

### Added
- `trackFirstOpen()` / `initialize(autoFirstOpen: true)`: `first_open` fires exactly once per install (persisted flag) with the raw Play **install referrer** string, read through the optional `almhdy_analytics/install_referrer` MethodChannel (Google's official Install Referrer client; absent/failed => event still fires without it).
- `sent_at` on every flushed event (server corrects clock skew); `locale`, `tz_offset_min`, `device_class`, and a `debug` flag for debug builds (excluded from reports server-side).
- Flush on app background (`WidgetsBindingObserver`), `navigatorObserver` (screen_view), `setSuperProperties`/`setUserProperties`, `startTiming`/`endTiming`.
- `maxEventAge` (default 7 days) drops events older than the server's late-event window.

### Fixed
- Disk queue is written **atomically** (temp file + rename), reads fall back to the temp file, a corrupt file or a single bad record no longer loses the queue.
- Persistence is debounced (800 ms) instead of rewriting the whole file on every event.
- Exponential backoff is now actually honoured (was computed but unused), with jitter and a 15-minute cap.
- Non-retryable responses (400/413/422) drop the batch instead of retrying forever.
- Request timeout (20 s) so a stalled network never wedges the flush loop.

### Compatibility
- Public API unchanged; all new parameters are optional with backward-compatible defaults (`autoFirstOpen: false`).

## [1.2.0] - 2026-11-15

### Added
- **Centralized Reports & Monitoring Client:** Added `AlmHdyReportsClient` providing type-safe querying of the unified Analytics & Reports backend:
  - `getOverview()`: Executive KPIs (DAU, WAU, MAU, total sessions, events).
  - `getUnifiedMonitoring()`: Crash-free session rates, crash grouping, server errors, and infrastructure health.
  - `getGeographicDistribution()`: Country and regional distribution metrics.
  - `getDeviceIntelligence()`: Device hardware models, OS versions, platforms, and app versions.
  - `getFunnels()`: Commercial funnel conversion tracking and trial conversion metrics.
  - `getFeatures()`: Feature adoption segmentation (high, moderate, low adoption).
  - `getCohorts()`: Weekly user cohort retention tracking.
  - `exportData()`: Full analytics data export in structured JSON or CSV format.
- **Client-Side Deduplication (`event_id`):** Every tracked event now automatically receives a client-generated UUID `event_id` (`ev_...`) enabling idempotent backend deduplication on retries.
- **Hardware & Geographic Dimensions:** `AlmHdyAnalytics.initialize()` now accepts optional `deviceModel`, `country`, and `region` attributes, and `AlmHdyEvent` serializes them for unified backend aggregation.

## [1.1.0] - 2026-11-08

### Added
- **Configurable `maxQueueSize`:** Added `maxQueueSize` parameter to `AlmHdyAnalytics.instance.initialize()` (default: 500 events). Enforces FIFO eviction when offline event volume reaches capacity, pruning the oldest events first and persisting state across application restarts.
- **Automatic `storagePath` Resolution on Mobile:** On Android and iOS targets, omitting `storagePath` now automatically resolves to `${getApplicationSupportDirectory().path}/almhdy_analytics_buffer.json` via `path_provider`. Explicit paths remain fully supported and take precedence.
- **Battery-Saving Timer Pause:** The periodic background flush timer now automatically pauses when the event queue is empty and immediately resumes when a new event is enqueued. Eliminates unnecessary CPU wakeups on battery-constrained devices.
- **Unit Test Suite:** Added unit test coverage across queue eviction, storage path resolution, and timer lifecycle states.

### Changed
- Offline buffer persistence is now executed synchronously during event enqueueing to prevent event loss if network flush fails.
- Bumped SDK version to `1.1.0`.

## [1.0.0] - 2026-11-08

### Added
- Initial release of AlmHdy Analytics Flutter SDK.
- Cross-platform support for Android, iOS, Windows, macOS, Linux.
- Offline buffer persistence in JSON file.
- Automatic batch flushing and session management.
- Zero-PII sanitization and opt-out support.
