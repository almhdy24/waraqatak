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

1. **Free trial (closed).** `CloudTrialAuthority` now asks the server (`CloudLicenses.startTrial`): one trial per installation key, hardware fingerprint and account, so a reinstall gets the same trial back and the clock is the server's. It needs the owner to enable trials for the app in the console (Licenses > Free trials). Without a key, offline, or with trials disabled the local rules still apply.
2. **Payments.** The old Elmahdi Pay SDK (payment methods, exchange rate, orders with proof upload) has no counterpart. Only `activation_service.dart` imported it, and it is gone. Selling is now manual: you issue the licence in the console and give the code to the buyer.
3. **Licences from the retired server.** Keys that do not start with `lic_` are honoured offline only and cannot be re-verified or deactivated remotely. Reissue them in the console when the customer asks.
4. **Deactivation from the app.** A seat cannot be released by the app; the owner releases it in the console (Licenses > the licence > Release). The app says so.
5. **Play install referrer.** The old analytics SDK read it for `first_open`. The Kotlin `MethodChannel` `almhdy_analytics/install_referrer` in `MainActivity.kt` is still read by `lib/services/analytics/v2/product_analytics.dart`, so nothing was removed there. The cloud SDK itself does not read the referrer.

## Added on top of main (cloud features)

- **Config file.** `assets/elmahdi-services.json` is read at startup (`AppCloudConfig.load`). The build-time `--dart-define=ELMAHDI_PUBLIC_KEY=ecp_...` overrides the key in the file. The shipped file holds a placeholder key, so a plain build stays offline-safe. Replace it with the file the console gives you (Apps > Add app > Download config) or keep using the define.
- **Server trial.** `CloudTrialAuthority` (see gap 1 above).
- **Send feedback.** Settings > Send feedback (`FeedbackScreen`, `FeedbackService`): kind and message (no email field). Sends only the typed text, app version, platform and language. The owner reads it in the console under Feedback.
- **Copy my device fingerprint.** On the licence screen (`DeviceFingerprintTile`). The fingerprint is the SHA-256 the licence server sees for hardware binding; the owner pastes it when issuing a licence pinned to this phone.
- **Push (on).** `lib/services/cloud/firebase_push.dart` (the only file that imports Firebase) starts after the first frame: it initialises Firebase from `android/app/google-services.json`, asks for the notification permission, sets `PushService.tokenProvider` and registers the token again on every refresh. Every step is best effort, so a missing file or a refusal leaves the app working without push. The cloud app needs the `push.register` scope and the Firebase service account must be saved under Providers in the console (prod). Send from Notifications > Push, first to a one-device audience.
- **Cloud backup (not done on purpose).** `CloudBackup` stores opaque blobs of at most 5 MiB and needs a signed-in cloud account (the Authentication service). The app has no cloud accounts, and its encrypted backups (`backup_encryption_service`, Google Drive backup) are normally larger than 5 MiB, so forcing it in would fail for real users. Revisit if you add cloud accounts or a small settings-only backup.

## Verification (this branch, low-RAM phone)

Added after the first migration pass: `dart analyze` is clean on every new or changed file (config file, trial authority, feedback, push, fingerprint tile and their tests). `flutter test` could not be run for these: starting it twice ended the Termux session on this phone, so the new tests (`cloud_config_file_test`, `activation_service_test` trial cases, `feedback_service_test`, `push_service_test`, `device_fingerprint_tile_test`) are written but UNRUN. Run them on a machine with more memory before a release.


- `dart analyze lib/services lib/widgets/activation_key_input_widget.dart`: no issues.
- `flutter test`, one file per run, all passing: `license_key_test`, `license_service_test`, `activation_service_test`, `support_diagnostics_test`, `server_licensing_and_trial_test`, `activation_key_input_widget_test`, `analytics_guards_test` (the guard asserts no source imports the removed packages).
- Not run: the whole app test suite, integration tests, any build, anything on a device, and any call to the live API.

## Merge note

The owner's uncommitted edits in the main `waraqatak` folder touch `lib/screens/activation_screen.dart`, `lib/screens/settings_screen.dart`, `lib/localization/app_localizations.dart`, `pubspec.lock` and the showcase tests. This branch changes none of those files except `pubspec.lock`; take this branch's `pubspec.lock` and run `flutter pub get`.
