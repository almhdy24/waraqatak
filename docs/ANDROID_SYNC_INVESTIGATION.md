# Android sync: root-cause investigation (camera, "internet required")

Branch `feat/device-sync-camera-fix` (base: `feat/device-sync-camera-fix`
6768b75, itself on `feat/device-sync-hardening` d86ecde = main 1.7.0-beta.1).
Phone: Samsung (SM-…), Android 16, Termux, 2026-12-23. Keys are shown as at
most their first 4 characters. No production state was created or changed.

## Summary

| Symptom | Root cause (evidence below) | Fix |
|---|---|---|
| A. QR camera does not work | `mobile_scanner` 6.0.11 rendered the CameraX preview through the deprecated `SurfaceTexture` API; Android Impeller support (`SurfaceProducer`) only arrived in 7.0.0-beta.6. Flutter 3.41 renders with Impeller (Vulkan on recent Samsung phones): black preview. The older barcode screen used the same plugin and screen code, so it was affected the same way. | `mobile_scanner` 7.5.0; own pairing scan screen with permission flow, no-preview panel, paste and picture fallbacks. Proven on an API 34 emulator with a release-built probe (preview in 6.0 s, QR decoded offline). |
| B. "Internet required" on the invite ("copy link text") path | Not one cause but several collapsed into a few "internet" messages (items 1-6): (1) builds before 1a4fae2 carry the old public key, whose scope list lacks `sync.use`, so the relay is "unavailable" locally and the invite fails with "internet sync switched off by the service"; (2) a fresh install that has not yet received the server flags reads every flag as off and says the service switched sync off; (3) the licence check collapsed "no answer", "expired", "rejected" and "legacy offline key" into "connect to the internet"; (4) the mobile-data guard and battery saver were reported as "PC not found over Wi-Fi or internet"; (5) every other block on "start" was mapped to `transport` ("no connection right now"). The phone was on mobile data during the investigation. | Each cause now has its own code and plain Arabic message, "copy details", and the mobile-data shortcut; "no internet" only after a real request failed with no network. Flags are fetched before "off" is concluded. |

Which of B's causes hit the owner's install cannot be told without the
installed build's commit or a log: adb is not available on this phone
(item 16). The new build names the cause on screen and in the diagnostics
report ("copy details").

## Production probes (read-only, 13 requests, ≥1.5 s apart)

App base `https://api.almhdy24.com/api/v1/projects/waraqatak/envs/prod/apps/waraqatak/`.
Old key = 1.6.2 asset (`ecp_…`), new key = HEAD asset (`ecp_…`), different keys.

| Request | Key | Answer |
|---|---|---|
| `GET config?platform=android&version=1.7.0` | none | 403 `denied` |
| same | invalid | 403 `denied` |
| same | old | 200, `sync_enabled: true`, `sync_relay_enabled: true`, `sync_min_protocol: 1` (JSON booleans and an integer) |
| same | new | 200, same flags |
| `GET sync/status` | none / invalid / old / new | 404 `not_found` for all |
| `GET sync/` and `GET sync/zz-probe-nonexistent` | new | 404 `not_found` (control) |
| `GET /api/v1/health` | none | 200 over HTTP/2 (≈4.5 s on this mobile link); IPv4 200 in 0.78 s; IPv6 fails at once (no route) |

* The relay routes are **POST only** (docs/SYNC_RELAY.md, branch
  `feat/sync-relay` of elmahdi-cloud): a GET is answered 404 before the
  scope check, so **whether a key holds `sync.use` cannot be proven with GET
  requests**. A POST to `sync/status` (signed, creates nothing) would answer
  it (`denied` 403 = no scope); not run because POST was not allowed.
* Both keys are valid for config, and the flags are exactly what the code
  expects (`sync_enabled`, `sync_relay_enabled` booleans, `sync_min_protocol`
  integer, all three in `AppOpsService.allowedConfigKeys`).
* Clock: phone minus server `Date` header between −0.3 s and +0.6 s over 10
  answers (relay limit 5 minutes).

## Checklist

**1. Message paths.** "Copy link text" (`link_device_screen.dart`) only copies
`inv.text`; the failure is earlier: `SyncService.startInvite` threw
`relay_disabled` whenever `relayAvailable` was false (flags not received or
relay flag off, cloud client not configured, or the bundled key's scope
list without `sync.use`) → "المزامنة عبر الإنترنت متوقفة من الخدمة الآن".
Other "internet" texts: `SyncScreen._start` mapped `licenceNeedsInternet`
and `licenceNeeded` to `licence_required` ("…اتصل بالإنترنت…") and
everything else (paused, owner off) to `transport` ("لا يوجد اتصال الآن");
`syncBlockText(licenceNeedsInternet)` ("نحتاج الاتصال بالإنترنت…") on the
status card; join `startJoin` threw `pc_not_found` ("…ولا عبر الإنترنت…")
for any relay unavailability and crashed on a null relay client; `syncNow`
reported `pc_not_found`/`transport` when the relay was refused by policy.
HTTP: the relay client throws `RelayError(status, code)` for JSON answers and
`SyncException(transport)` for network errors and non-JSON pages; both used
to reach the screen as the raw code (unknown codes fell to a generic text).
**Fixed:** `lib/sync/sync_issue.dart` classifies every failure; all screens
show `SyncIssueView` (message, copy details, mobile-data shortcut).

**2. Local connectivity pre-check.** No connectivity plugin. The native
`netState` uses `NET_CAPABILITY_INTERNET` (not `VALIDATED`), but
`relayAllowedNow` refused the relay when it was false, before any request.
**Fixed:** only the owner's policies (mobile data, battery saver) decide;
the network state is read after a failure to tell offline from unreachable.
Tests: `flags_off_test.dart`, `sync_issue_test.dart`.

**3. Mobile data / battery saver.** Default "sync over mobile data" is off;
the guard was reported as `pc_not_found` (or not at all for the invite,
which ignored it). This phone: interfaces `rmnet0` (mobile data, up) and
`swlan0` (Samsung mobile hotspot), no `wlan0`: **on mobile data** during the
investigation. **Fixed:** `mobile_data_off` ("المزامنة عبر الإنترنت متوقفة على
بيانات الجوال") with a one-tap switch; `battery_saver` for automatic syncs.

**4. Remote flags on a fresh install.** Cached in SharedPreferences
(`ops_remote_config`); fetched at start (`AppOpsService.init` → `syncAll`),
10 s timeout, throttled to once an hour (the throttle time is set before the
request, so one failed start-up fetch blocks unforced refetches for an hour).
Before the first successful fetch every flag reads false → "service paused".
Key names and types match the server (probe). **Fixed:** `ensureFlags()`
forces one fetch (30 s cooldown) before concluding "off"; when the flags never
arrived the message is the network classification or `flags_missing`.

**5. Key and scope.** HEAD asset: scopes `config.read, crash.write,
events.write, feedback.write, flags.read, licenses.use, notices.read,
push.register, sync.use`, generated 2026-12-22T20:25Z (commit 1a4fae2). The
1.6.2 asset (and every build before 1a4fae2) lacks `sync.use`; the app checks
the asset's list locally. Server-side scope: not provable read-only (see
probes). If a POST shows `denied`: console → Apps → waraqatak → API keys →
new **public** key with the old scopes plus `sync.use`; do **not** revoke the
old key (1.6.x users use it); replace only `public_key` (and `generated_at`,
`scopes`) in `assets/elmahdi-services.json`. The file structure is
`version, project, env, app, platform, client_id, api_base, public_key,
services, scopes, generated_at`.

**6. Licence freshness.** Local stamp `app_licence_ok` must be ≤ 7 days old
(`SyncGate.maxConfirmationAge`); set after `verifyLicenseDecision` answers
valid, a trial claim answers active, or a relay `hello` succeeds. The relay
needs a hello < 24 h old (428 `hello_required`; `RelayChannel._call` says
hello and retries once). A legacy offline licence key could never be
confirmed (`confirmOnline` returned false) → permanent "connect to the
internet". **Fixed:** `SyncLicence.check` returns confirmed / invalid /
legacyKey / unreachable; 428 after the retry → `licence_stale`; 402 →
`licence_invalid`; legacy → `licence_legacy_key`; unreachable → offline or
server unreachable.

**7. Signing and clock.** `RequestSigning.sign` (vendored, unchanged) signs
`POST`, `uri.path` (full path including `/api/v1/projects/…/apps/waraqatak/sync/<route>`),
group, timestamp ms, nonce and body hash; the conformance vectors
`conformance/request_signing.json` pass in CI (`test/sync/conformance_test.dart`).
Native crypto: the start-up self-test result is in the diagnostics report
("crypto self-test"); Ed25519 is deterministic and both backends are checked
against the same vectors. Clock skew on this phone < 1 s (probes); the app now
records the server `Date` of relay answers and shows the skew.

**8. Network stack.** DNS: 1 A and 1 AAAA record; IPv6 has no route on this
network (fails at once, so the fallback to IPv4 is immediate). TLS 1.3,
chain leaf → Let's Encrypt YR1 → ISRG Root YR (cross-signed by ISRG Root
X1), verify OK, valid until 2027-01-31. HTTP/2 OK. No proxy, no VPN
interface. App HTTP: `package:http` (Dart `HttpClient`, system trust store),
no pinning, no `badCertificateCallback`, no network security config; relay
timeout 30 s, config 15 s/10 s; no automatic retries apart from the timer.

**9. Android specifics.** Merged release manifest: `INTERNET` and
`ACCESS_NETWORK_STATE` present (CI `check_release_shrink.sh --permissions`).
No network security config, cleartext not needed. HTTP and JSON are Dart
code (no R8 impact). Data Saver/background restrictions: not readable from
Termux; the app syncs only in the foreground.

**10. Permission flow.** New `SyncCameraChannel.kt` + scan screen: request on
open (after the first frame, each time without the permission); denied,
permanently denied (settings button), restricted (device policy) panels;
the privacy switch's state is not readable by apps (only whether it exists):
a black preview is covered by the 5 s no-preview help panel. Manifest:
`android.hardware.camera` and `.autofocus` `required="false"` (CI gate).

**11. Release artifact.** CI `tool/check_release_artifact.py` on the R8 APK:
`libbarhopper_v3.so`, `libimage_processing_util_jni.so`,
`libsurface_util_jni.so`, `libflutter.so`, `libapp.so` for arm64-v8a and
armeabi-v7a; the bundled models; `Camera2Config$DefaultProvider`,
`MetadataHolderService`, `BarhopperV3`, the app channels in the dex; scanner
plugin, `ProcessCameraProvider`, `ImageAnalysis`, `BarcodeScanning`,
`ImagePickerPlugin` in the R8 mapping. All present; the gate fails the build
otherwise.

**12. Model.** Bundled ML Kit barcode 17.3.0 (models in
`assets/mlkit_barcode_models`, 0.88 MB) in 6.0.11 and in 7.5.0; no
unbundled declaration (gate). Universal release APK 102,966,576 → 103,363,303
bytes (+0.38 MB) for the plugin upgrade; no model size change.

**13. FLAG_SECURE.** The join screen used to set it for its whole life, so the
scanner opened on top of a secure window. Now: scan screen clears it and never
sets it; join screen only while the link-text field or the 6 digits show;
invite screen (QR + code) keeps it and clears it on exit (widget tests).

**14. Lifecycle.** Scan screen stops the camera on inactive/paused, starts it
on resume (and re-checks the permission after the settings page), ignores the
permission dialog's pause, disposes the controller, surfaces controller
errors (e.g. `controller_already_initialized` when another screen holds the
camera) in the help panel and the diagnostics ("last camera error").

**15. Older barcode feature.** Same plugin and the same `BarcodeScannerScreen`
was used by both; the join screen pushed it under FLAG_SECURE. Fixed by the
plugin upgrade (its `errorBuilder` adapted to 7.x).

**16. Live logs.** `adb` is not installed in Termux and not paired; not set
up (as instructed). The release build logs codes under the tag
`WaraqatakSync` (camera, permission, `ui_*`, scanner, sync classification),
so `adb logcat -s WaraqatakSync` is useful on the next device test.

## Emulator proof (camera)

Workflow `Camera emulator` (API 34 x86_64, release-built probe with the app's
Android side, network off): QR image decoded (`probe_decode_ok`), preview
started 6.0 s after start (`camera_started`), permanently denied →
`ui_permanently_denied` panel, no crash. The emulated camera delivers frames
to CameraX; it cannot show a QR, so live QR decoding is covered by the image
path.

## What remains unproven

* The real Samsung run of 7.5.0 (expected fixed by the documented Impeller
  support; to verify on the phone).
* Server-side `sync.use` on the new key (needs one signed POST to
  `sync/status`).
* Which of B's causes the owner's install hit (installed commit unknown; no
  logcat).

## Independent review (Codex, gpt-6.3-astra, high, read-only)

Run on the working tree after the classification change; every finding was
checked against the code before acting:

| # | Finding | Verdict | Action |
|---|---|---|---|
| 1 | Licence check called "unreachable" without a request (no cloud client, no installation key) | confirmed (`ActivationService.verifyLicenseDecision`) | `LicenceCheck.notConfigured` / `notActivated` → `cloud_not_configured` / `licence_not_activated` |
| 2 | Join screen disabled its buttons while the licence awaited online confirmation, but that confirmation runs in those buttons | confirmed | `licenceNeedsInternet` no longer disables them (test) |
| 3 | Other wording that mentions the internet (waiting status, LAN-only `pc_not_found`, `leave_offline`) | partly | kept: they describe a real LAN/relay situation, not a false "no internet" |
| 4 | Join polling cancelled before decoding the answer; a decode error left "waiting" forever | confirmed | decode errors now fail the attempt |
| 5 | Approval admits the device before the relay delivery | confirmed, pre-existing, shared with Windows | not changed (sync orchestration; Windows lists it as a known beta limitation) |
| 6 | Non-`SyncException` errors escaped the invite/join handlers | confirmed | caught and classified |
| 7 | Quiet background syncs re-logged the same policy error every tick | confirmed | logged once per code |
| 8 | Android reports "metered" with no network → false `mobile_data_off` | confirmed (`isActiveNetworkMetered`) | metered counts only on a real network |
| 9 | Unknown server codes shown as-is | low risk (server codes, `[a-z0-9_]`) | capped at 40 characters |
| 10 | Route names in the trace not allow-listed | confirmed | known relay routes only, else `other` |
| 11 | Clock skew paired an old server Date with a newer local time | confirmed | both set together from one answer |

## Findings that may apply to Windows (not verified there)

The Windows session had ended when these were found; check each on
`waraqatak-windows` before changing anything.

1. Join screen buttons disabled while the block is `licenceNeedsInternet`,
   although the online licence check runs inside those buttons' handler.
2. Join polling cancelled before decoding the PC's answer; a decode error
   other than `SyncException` left the attempt "waiting" for ever.
3. `SyncLicence.confirmOnline` collapsing unreachable, expired, rejected,
   legacy offline key, no cloud client and no installation key into one
   "connect to the internet" message.
4. Fresh install: flags read as "off" before the first successful config
   fetch, and one failed start-up fetch blocks unforced refetches for 1 h.
5. Relay answers to classify: 403 `denied` on a sync route = key without
   `sync.use`; 404 `not_found` = route missing; a non-JSON page arrives as
   `SyncException(transport, 'HTTP nnn')`.

## CI evidence (commit b8533d9)

* CI: https://github.com/almhdy24/waraqatak/actions/runs/51219515829 (all
  tests, device sync tests 149, 100k migration, R8 release build with the
  artifact gate "release artifact check passed", APK 103,396,071 bytes).
* Camera emulator: https://github.com/almhdy24/waraqatak/actions/runs/51219516051
  (`probe_decode_ok`, preview started 6.2 s after start, denied path panel).
* CI tests never reach the network: flutter_test answers every HTTP request
  with 400 locally (its warning is in the log); the sync screen tests use an
  explicit fake relay.

## Deep review of sync and linking (Codex gpt-6.3-astra, high, read-only)

46 findings (8 critical, 23 high). Each was checked against the code. The
rule applied for 1.7.0 Beta 2: fix contained app-side defects now (pairing
security, races, stuck states); do **not** rush changes to sync semantics
that the Windows app shares (they would diverge the two apps and could cause
the data loss they aim to prevent). Those are listed for a coordinated fix
with Windows before 1.7.0 final.

### Fixed in Beta 2 (verified)

| # | Finding | Fix |
|---|---|---|
| 8 | A previously unlinked device pairing again with its old identity was "admitted" (the engine's `admitDevice` is a no-op for any known identity, revoked included) and received an acceptance with the **current keyring** | `approve()` refuses a revoked identity before anything else and checks the roster entry is active after admission; regression test (no answer posted) |
| 7 | `approve()` admitted the device before the deadline check and before knowing the answer could be delivered; with no relay client it reported "approved"; only `SyncException` caught | deadline/single use (`accept`) and relay client checked **before** admission; any error classified |
| 25 | `syncNow` set `_session` after several awaits: a timer and a tap could run two sessions | guard taken synchronously before the first await |
| 45 | "log once" dedupe compared with an error already cleared | compares with the previous session's error |
| 30 | Invite text asked to compare the 6 digits **before** approving, but the PC computes them only after the approval | wording follows the real order (approve, then compare; unlink on mismatch) |
| 33 | Leaving the join screen kept a waiting attempt polling; a late `startInvite` after the screen closed left an orphan poll | attempt abandoned on dispose; late invite cancelled |
| 37 | Join screen hid the licence reason once its buttons were no longer disabled by it | reason shown independently of the buttons |
| 38 | Approve `_busy` not reset on non-sync errors; mobile-data shortcut called back after the screen closed | `finally`; mounted guard |
| 43 | Picture result could close the scan screen after a live detection already did | one result only |

### Confirmed or plausible, not changed in Beta 2 (shared sync semantics; coordinate with Windows)

| # | Sev. | Finding | Status |
|---|---|---|---|
| 1 | crit | Restore with sync triggers active; a session before `onAfterRestore()` could seal the restore's deletes | plausible; restore path is shared; needs a restore barrier |
| 2 | crit | Incoming revision can replace a row edited locally during a session (edit not yet sealed) | plausible race in the shared store; needs a dirty check at apply |
| 3 | crit | Edits made while waiting for a snapshot are replaced by it | known (restore banner asks to sync first); needs a write barrier or queue |
| 4 | crit | Editing an already-synced payment is not sent (append-only facts) | consistent with documented R1-type limits; needs reversal facts or a block while linked |
| 5 | crit | Remote delete of a document issued/paid elsewhere cascades its payments | plausible; needs financial delete guards at apply |
| 6 | crit | Incoming changes bypass closed accounting periods | plausible; needs the period lock at apply (conflict instead) |
| 9 | high | Stale dirty mark can consume a newer delete mark | plausible; read marks inside the chunk transaction |
| 10 | high | Ops over 64 KiB are logged and dropped from the queue | documented contract limit (4.4); surfacing needed |
| 11 | high | Return refunds not portable | documented risk R1 |
| 12 | high | Draft upfront payment recomputed to 0 by sealing | plausible; needs draft intent kept |
| 13 | high | Reapplying an edit-after-delete conflict on a tombstoned id stays local | plausible |
| 14 | high | Delete refused by a foreign key leaves a tombstoned live row | plausible |
| 15 | high | Journal rebuilt by backfill after sync (audit history) | documented risk R2 |
| 16 | high | Founding/join interrupted half way | plausible; needs a resumable phase |
| 17 | high | Secure storage vs database membership after a kill | plausible |
| 18-24 | high | Deferred refs, re-created natural keys after a sealed delete, reconciliation/seal child encoding, business uniqueness on concurrent roots, cash shifts across devices, cost reconciliation, warehouse of deferred movements | to verify one by one with the Windows owner |
| 26-29, 31 | high | Leave/rollback not waiting for all work; offline leave/unlink retry; invite poll overlap; pairing authorization re-check | partly mitigated (25, 33, 7); rest open |
| 32, 34-36, 39-42, 44, 46 | med/low | Join "done" without snapshot, background pairing polls, safety-backup growth, licence renewal while blocked, digest mismatch reported as LAN success, post-open trigger transaction, staging sidecars, FLAG_SECURE timing, diagnostics vocabulary, LAN candidate after failed handshake | open; none is a confirmed local data loss |

These open items go to the 1.7.0 final checklist; until then the beta notes
keep advising a backup before updating and syncing before restore/leave.

## UX and flow review (Codex gpt-6.3-astra, high, read-only)

88 findings, checked against the code. Fixed in Beta 2 (text and screen
behaviour only, no sync-semantics change):

* Step order and labels: approve button «الموافقة على طلب الربط»; after
  approval "compare the 6 digits, then confirm on the PC" instead of
  "linked"; waiting text «في انتظار طلب الربط من الكمبيوتر…»; join confirm
  «الرقم نفسه، استيراد بيانات الكمبيوتر»; "unlink the PC now" (was "this
  device"); joining-side expiry wording; a code mismatch has its own message
  (unlink this phone on the PC if it appears there).
* Ways forward: "checking settings" indicator while the start block loads;
  retry button when the flags never arrived (forces a fetch); "check the
  licence now" on a linked phone blocked by an unconfirmed licence; Sync now
  disabled with «المزامنة جارية الآن…» while a session runs; cancel button on
  the invite; empty paste rejected locally with guidance; retry after a used
  or expired code clears the text and the old listener; the mobile-data
  shortcut on the join screen retries the join.
* Honest status: "no PC linked yet" instead of "PC not found" right after
  founding; invite blocked up front when a PC is already linked (one PC per
  group); log lines for informational events no longer read as failures;
  `seal_before_restore` failure logged as a failure; future-dated licence
  stamp re-checked (same rule as the gate).
* Wording of consequences: founding mentions the average-cost review and
  no merging; rollback says newer invoices/payments/edits leave this phone;
  data limits shown before linking; mobile-data note covers metered networks;
  restore banner fits joins too; paid mismatch points to «فحص سلامة البيانات»;
  offline stop tells the owner to unlink this phone on the main device.
* Scanner: only a Waraqatak link code (`WQS1…`) closes it, also from a
  picture; no new permission dialog on returning from another app after a
  denial; "no camera picture?" stops the camera and late events cannot
  replace the help panel; a failed settings open says what to do.
* Accessibility: the 6 digits are read digit by digit, left to right; the QR
  has a short description instead of an instruction.
* Start-up: the failure note says "nothing changed" only when an upgrade was
  running; a failed share says so; the share subject is localized.

Deferred (need state-machine or shared-protocol changes; on the 1.7.0 final
checklist with the deep-review items): import-complete vs linked states (1),
write barrier while awaiting a snapshot (2), rollback staging and pinned
pre-link backup (3-5), admission tracking and mismatch revocation (6, 9, 10),
durable offline leave/unlink delivery (11, 13), last-admin handover (12),
removed-device state (14), verification failure and skipped documents
surfaced (15, 16), conflict review with both versions (19-21), separate pause
preference (35), status precedence (36), cancellation identities and
lifecycle coordination (31, 62), dialog scrolling and small screens (76, 77),
directional isolates and a full Arabic style pass (81, 85), and the rest of
the medium/low items.
