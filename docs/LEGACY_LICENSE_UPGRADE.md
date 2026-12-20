# Legacy licences survive the Cloud SDK upgrade

Scope: a customer activated through the retired licensing server (old Elmahdi Pay), has the app installed, and updates to the build with Cloud SDK 2.3.0. Compared: `be1cb13` (last release before the migration) against this branch. Static reading only; the test below runs on GitHub CI, not on the phone.

## What the old code stored

`lib/services/license_service.dart`

| Line | Storage key (secure storage) |
|---|---|
| 104 | `wq_license_key` (short key `XXXX-XXXX-XXXX` or signed `payload.signature`) |
| 105 | `wq_license_expiry` |
| 106 | `wq_license_status` |
| 107 | `wq_license_type` |

`git diff be1cb13 HEAD -- lib/services/license_service.dart` shows these four constants unchanged. The only new key is `wq_cloud_installation` (line 114), a different name, so nothing is overwritten.

The storage backend is `FlutterSecureStorage` with `resetOnError: false` (`license_service.dart:40-41`); no hunk in the diff touches it and `git diff be1cb13 HEAD --stat -- android` is empty, so the native side is unchanged.

## The new code reads exactly the same values

- Entitlement is computed only from those stored values (`license_service.dart:264-322`):
  - status `revoked` or `expired` is honoured as stored (267, 273);
  - the stored end date is compared with a clock that never runs backwards (`_effectiveNow`, 409);
  - an unreadable stored expiry never means "unlimited" (295);
  - installs from before expiries were stored fall back to the date inside a signed key (300);
  - no end date is valid only for lifetime or perpetual types, or when no type was stored (308), so early installs are not locked;
  - expired when the end date has passed (314).
  The diff shows none of these lines changed.
- **There is no signature check and no public key in the app.** `license_key.dart:10` says the signature is verified by the server. The app only reads the claims. So "verify against the same public key" does not apply: there is nothing that could start rejecting an old key.
- **No migration step exists** that rewrites or deletes the four keys. The only writer of `wq_license_*` is `storeLicense` (called after a successful cloud activation) and the cloud re-check below.

## Offline and no server record

`verifyLicenseOnline()` (`license_service.dart:554`) returns early for any stored key that is not a cloud key:

```
562:      if (!ActivationService.isCloudStoredKey(key)) return;
```

`isCloudStoredKey` is `stored.startsWith('lic_')` (`activation_service.dart:146,154`). Short keys and signed keys do not start with `lic_`, so a legacy licence is never sent to the cloud, never marked revoked and never changed by a cloud answer. It stays licensed until its own end date, with no network.

The callers are `app_ops_service.dart:306` (verifyLicenseOnline) and `:307` (syncTrialWithServer, which returns early while a licence is active, `license_service.dart` start of `syncTrialWithServer`).

## What can still go wrong (not a regression, but real)

- **Reinstall, clear data or a new phone:** the four storage keys are gone and the old server no longer exists, so the licence cannot be re-activated. Issue a new cloud code (device licence, ideally pinned to the phone's fingerprint, which the licence screen can now copy).
- A legacy licence is not shown in the cloud console and cannot be revoked or released remotely.
- The removed `ShortLicenseKey` helper only parsed codes typed into the activation box; stored values are read as plain strings, so removing it does not affect stored licences. A user who now types an old short code gets the normal "not valid" result: the old server cannot confirm it.

## Test

`test/services/legacy_license_upgrade_test.dart` (fake fixtures, in-memory storage, no SQLite, no plugins) checks: timed legacy licence stays licensed; expires on its own date and is never reported revoked; lifetime and typeless installs stay licensed; a signed key without a stored expiry uses its claim; `verifyLicenseOnline` makes no request and changes nothing; creating the cloud installation key leaves the stored licence untouched; stored `revoked` / `expired` status is kept. It was analysed locally (`dart analyze`) and runs on CI.
