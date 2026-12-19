# Migration to the Elmahdi Cloud SDK

Branch `feat/elmahdi-cloud-sdk`. The app now talks to Elmahdi Cloud (`https://api.almhdy24.com`, project `waraqatak`, environment `prod`, app `waraqatak`) through the vendored SDK in `packages/elmahdi_cloud` (version 2.2.0, source in `VENDORED_FROM.txt`). The old SDKs `packages/almhdy_analytics` (analytics 1.3.0) and `packages/elmahdi_pay_flutter` (Elmahdi Pay client) are removed from `pubspec.yaml` and from the tree.

## Build-time configuration

The public client key (`ecp_` plus 64 hex characters) is not in the source. Build with:

```sh
flutter build apk --dart-define=ELMAHDI_PUBLIC_KEY=ecp_...
```

Without it (`CloudConfig.placeholderKey`) the app never sends anything to the cloud and keeps working offline. Create the key in the console: API keys > Create key (public), app `waraqatak`, scopes `licenses.use`, `config.read`, `notices.read`, `events.write`, `crash.write`. All calls go through `lib/services/cloud/cloud_clients.dart`, which tests replace with a mock HTTP client.

## Map

| Old | New | Notes |
|---|---|---|
| `elmahdi_pay_flutter` activation call in `activation_service.dart` | `CloudLicenses.redeem(code, deviceName:)` | The code is single use. The app stores only a masked label with prefix `lic_`, never the code. |
| licence re-verification | `CloudLicenses.check()` and `access.allows('pro')` | Sends the installation key and hardware fingerprint headers; offline grace is unchanged. |
| installation id | `newInstallationKey()` | Stored locally, 64 hex. |
| `almhdy_analytics` events | `CloudAnalyticsSink` (`lib/services/analytics/cloud_analytics_sink.dart`) to `events` | The app's allowlist and privacy guards still run first; only event names go out. |
| analytics error reports | crash reports to `crash` (scope `crash.write`) | Messages pass through `error_sanitizer.dart`. No personal data. |
| app ops config and announcements | Remote Config (`config`) and notices (`notices`) in `app_ops_service.dart` | ETag cache in the SDK. |
| support diagnostics | crash report with sanitized text | Covered by `test/services/support_diagnostics_test.dart`. |

## GAPS (the new API cannot do these, nothing is faked)

1. **Free trial authority.** Elmahdi Cloud has no trial endpoint. `TrialAuthority` stays as an adapter; the default `LocalOnlyTrialAuthority` is local only, so a reinstall can restart a trial. If you want a server-enforced trial, issue a time-limited licence from the console instead (Licenses > Issue, 7 days).
2. **Payments.** The old Elmahdi Pay SDK (payment methods, exchange rate, orders with proof upload) has no counterpart. Only `activation_service.dart` imported it, and it is gone. Selling is now manual: you issue the licence in the console and give the code to the buyer.
3. **Licences from the retired server.** Keys that do not start with `lic_` are honoured offline only and cannot be re-verified or deactivated remotely. Reissue them in the console when the customer asks.
4. **Deactivation from the app.** A seat cannot be released by the app; the owner releases it in the console (Licenses > the licence > Release). The app says so.
5. **Play install referrer.** The old analytics SDK read the Play install referrer for `first_open`. The new SDK does not. The Kotlin `MethodChannel` `almhdy_analytics/install_referrer` in `MainActivity.kt` is now unused by Dart code; remove it or keep it for a later referrer feature.

## Verification (this branch, low-RAM phone)

- `dart analyze lib/services lib/widgets/activation_key_input_widget.dart`: no issues.
- `flutter test`, one file per run, all passing: `license_key_test`, `license_service_test`, `activation_service_test`, `support_diagnostics_test`, `server_licensing_and_trial_test`, `activation_key_input_widget_test`, `analytics_guards_test` (the guard asserts no source imports the removed packages).
- Not run: the whole app test suite, integration tests, any build, anything on a device, and any call to the live API.

## Merge note

The owner's uncommitted edits in the main `waraqatak` folder touch `lib/screens/activation_screen.dart`, `lib/screens/settings_screen.dart`, `lib/localization/app_localizations.dart`, `pubspec.lock` and the showcase tests. This branch changes none of those files except `pubspec.lock`; take this branch's `pubspec.lock` and run `flutter pub get`.
