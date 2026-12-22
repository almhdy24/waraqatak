# Android device sync (contract v1.0.0-rc.2)

Branch `feat/device-sync` of `almhdy24/waraqatak`, from tag `v1.6.2` =
`9e0e076` (pubspec `1.6.2+38`, the live Play release; it is also
`origin/main`). Version bumped to `1.7.0+39`; nothing released. The package
is vendored with `tools/sync-package.sh v1.0.0-rc.2` from
`almhdy24/waraqatak-sync` commit `470f0ca` into `packages/waraqatak_sync`
(byte-identical to the Windows copy; never edited here; CI checks
`VENDORED_FROM.txt`).

Sync is **off by default**. It runs only when the owner turned it on, the
remote switches allow it (`sync_enabled`; `sync_relay_enabled` for the
internet; `sync_min_protocol` met), and the licence or trial is active and
was confirmed by the server within 7 days.

## Where things are

Same files as Windows (`docs/WINDOWS_SYNC_NOTES.md` on `feat/windows-sync`)
unless noted. The shared files (`database_helper.dart`,
`journal_backfill_service.dart`, `screen_access_policy.dart`,
`backup_service.dart`, `app_ops_service.dart`, the guard tests) received
the Windows hunks unchanged.

| Part | File |
|---|---|
| Migration v67 + cash shift index | `lib/sync/sync_schema.dart` (Windows code; per-start backfill see D2) |
| Pre-migration copy of the database file | `lib/sync/sync_migration_safety.dart` (Android) |
| Codec, store, sync writer, derived values, sealer, founding | `lib/sync/*.dart` (Windows code, unchanged) |
| Secrets | `lib/sync/sync_secrets.dart` (flutter_secure_storage, Keystore-backed) |
| Gate and licence freshness | `lib/sync/sync_gate.dart` (`SyncLicence`, Android) |
| Crypto backend | `lib/sync/sync_crypto.dart` (Android) |
| LAN client, NSD, network state, FLAG_SECURE | `lib/sync/lan_discovery.dart`, `android/.../SyncNetChannel.kt` (Android) |
| Orchestration | `lib/sync/sync_service.dart` (Windows code, Android transport/lifecycle) |
| Screens, strings | `lib/screens/sync/`, `lib/widgets/sync_widgets.dart`, `lib/localization/sync_strings.dart` |
| Tests | `test/sync/` (CI jobs `sync`, `sync-large`; `release-build`) |

## Readings that must match Windows (all kept)

1. Average cost: the app's weighted average replayed by (date, movement or
   document sync id, quantity, unit cost) — Windows A3; same code
   (`SyncStockWriter`).
2. LAN digest: per table, canonical JSON of `[row id, wire row]` sorted by id,
   ledger rows with `_c` children sorted by child id, live rows only (A8);
   same code.
3. Multi-column natural keys joined with U+0000 (A4, `SyncSchema.keySeparator`).
4. `reconciliation_items.item_key`: `<kind>:<id>:<day>[~amount]`,
   `manual`/`closing` → manual entry, others → document, unresolved `L<id>`
   (A5); same codec.
5. `documents.paid`: invoices/purchases `max(0, Σ payments)`; receipts and
   vouchers their total (A2). **Known gap R1**: return refunds and
   custom-document amounts do not reach other devices in rc.2 (needs a
   contract change; not fixed here).
6. Restore: new replica, device key kept, full resync, unsent pre-restore
   changes sealed and sent, banner "sync first" (A6, `onBeforeRestore`/
   `onAfterRestore`).
7. Non-empty joining device: **replace only**, never merge, after the
   automatic safety backup (A7). The join screen says so before step 3.
8. Missing `sync_min_protocol` = 1; a non-integer value fails closed (A10,
   `RemoteSyncFlags`, identical code).
9. Six-digit code (A1): the phone cannot show it before the PC approves (the
   QR pins only the PC's device id). The phone shows it when the answer
   arrives and joins only after the owner confirms; the PC shows device name
   and code and, after approving, "unlink this device now". When the phone
   invites a PC, it shows the QR **and "copy link text"** (the PC pastes it).
10. Remote documents go through the reviewed sync writer
    (`lib/sync/sync_stock_writer.dart`), exempted in the single-stock-writer
    guard exactly like Windows.
11. Fixed assets and bank reconciliation: read-only with a banner on a
    linked non-admin device (sealer never sends them from such a device).
12. Attachments (images, logos, seal files) are not transferred (R5); FIFO
    valuation is not recomputed by sync (R6).

## Android decisions and divergences from Windows

| # | Decision | Why |
|---|---|---|
| D1 | **Phones never listen.** No LAN server, no mDNS responder: the phone is a LAN *client* of the PC (contract 7.1). Discovery order: last working address, QR candidates, NSD (`_waraqatak._tcp`), bounded /24 probe (skipped on battery saver). Only private IPv4 `host:port` that answer the ping are used; the PC must pass the signed handshake with a roster key (or the pinned inviter key before the first snapshot). | Contract 7.1; no exposed listener on phones. |
| D2 | `SyncSchema.postOpen` runs the id backfill **only on linked devices**; founding runs it once before sealing. | `WHERE sync_id IS NULL` scans every synced table at every start; a large shop with sync never turned on would pay it daily. Rows still without an id get one from the codec when first sealed, so the result is identical. Measured in `android_migration_large_test.dart`. |
| D3 | Pre-migration **file copy** `warqatek_free.db.pre-v67` before the first v67 upgrade, deleted 14 days after a successful open. | Every user gets the migration. The upgrade itself is one sqflite transaction (rolls back when interrupted; tested). |
| D4 | Licence freshness: the licence code keeps no "last confirmed" time, and its code is not touched. Sync stamps `app_licence_ok` after a server answer "active" (`verifyLicenseDecision` for licences, the trial status for trials, called only when locally entitled) or a successful relay `hello` (the relay re-checks, 8.2.1). | Same rule as Windows (7 days), without changing licence code. |
| D5 | Relay sessions: never on a metered network unless the owner turns on "Sync over mobile data" (default off); with battery saver only when the owner presses "Sync now"; timer 2 min (10 min on battery saver). The phone uses the relay only when the PC is not reachable on the LAN (the PC forwards), or as an admin phone with a snapshot to upload. | Data cost and battery for shop owners. |
| D6 | No background work: a 15 s timer only while the app is in the foreground (stopped on pause, resumed on resume); no foreground service, no WorkManager. | Task rule; no new permissions. |
| D7 | Crypto: `SyncCryptography` = cryptography_flutter (native Ed25519, X25519, ChaCha20-Poly1305, AES-GCM) + XChaCha20-Poly1305 for messages ≥ 32 KiB in a background isolate (pure Dart, same bytes). A known-answer self-test against `conformance/crypto.json` runs at start; on any mismatch the pure-Dart backend (also isolated) is used. HKDF stays inline (tiny). | XChaCha20 has no platform implementation; a 64 MiB snapshot would freeze the UI. Native results are verified on the device itself, not assumed. |
| D8 | `FLAG_SECURE` while the QR or the 6 digits show (join and invite screens). | No screenshots of a live code. |
| D9 | Strings: Windows keys and wording, "this phone"/"the PC" where the meaning differs; firewall help replaced by Wi-Fi help (same network, guest networks). | Contract 12. |
| D10 | Device name = phone model (`LicenseService.getDeviceModel`), never the owner's name. | Shown to the other devices. |

## Measurements (CI, ubuntu runner, run on commit a3a5aa8)

| What | Result |
|---|---|
| v24 (oldest kept schema) -> 67 through the app open path | 294 ms (small fixture) |
| v28 -> 67 | 445 ms |
| v66 -> 67, 2,500 invoices | 87 ms |
| v66 -> 67, **103,000 documents** (94.5 MiB file): file copy + upgrade + post-open | **3.2 s** |
| Per-start sync step on 103,000 documents | unlinked 0 ms, linked 48 ms |
| Trigger overhead, 9,000 writes (3k product inserts, 3k updates, 3k contact inserts) | not measurable: 92-107 us per write with triggers vs 114-164 us without across two runs (order effects dominate; each trigger is one `INSERT OR REPLACE` into `sync_dirty`) |

Phones are slower than the runner (roughly 3-6x); the 100k upgrade is then
about 10-20 s once, at the first start of 1.7.0, behind the splash screen.

## Permissions (manifest)

| Permission | New? | Why |
|---|---|---|
| `ACCESS_NETWORK_STATE` | yes, normal | Metered network and battery-saver checks before relay sync; Wi-Fi vs mobile. |
| `CHANGE_WIFI_MULTICAST_STATE` | yes, normal | Multicast lock held only while NSD looks for the PC, always released. |
| `INTERNET` | existing | Relay and LAN TCP. |
| `CAMERA` | existing | QR scan; asked only when the owner opens "Scan the code" (screen explains first), paste fallback. |

Not added: `ACCESS_LOCAL_NETWORK`, `NEARBY_WIFI_DEVICES`, location, foreground
service. Official Android docs (developer.android.com,
privacy-and-security/local-network-permission, checked 2026-12-22): with
targetSdk ≤ 36 local network access is granted by `INTERNET` and the app must
**not** declare or request `ACCESS_LOCAL_NETWORK`. **When targetSdk moves to
37**, declare `ACCESS_LOCAL_NETWORK` and request it at runtime before the
first LAN session (or switch discovery to the NSD system picker
`DiscoveryRequest.FLAG_SHOW_PICKER`, which needs no permission); without it
LAN TCP times out and sync falls back to the relay. `tool/check_release_shrink.sh --permissions`
fails the release build if any of the "not added" permissions appears.

## Security pass

* **Secrets**: device key and keyring only in flutter_secure_storage
  (Android Keystore). `android:allowBackup="false"`, and
  `backup_rules.xml`/`data_extraction_rules.xml` exclude the secure store
  from cloud backup and device transfer (unchanged). The app's `.waraq`
  backup lists its tables explicitly and contains no `sync_*` table; test
  "keys never reach the database, the sync log or a backup".
* **Logs / crash reports**: sync logs codes and short prefixes only; restore
  hook failures log the exception type; crypto self-test logs one line
  without values.
* **QR replay / photo**: single use, 2 minutes by the PC clock, refused on the
  phone already when expired (before any request is sent), inviter pinned
  (tests in `security_test.dart`, `sync_screens_test.dart`).
* **Unlink while offline**: revocation and rotation travel in the batch
  stream; relay revoke retried (`app_pending_revoke`); revoked device cannot
  open a LAN session nor read later batches (tests).
* **Clock skew**: > 5 min refuses the session, nothing applied (test); plain
  message asks to set automatic time.
* **LAN exposure**: the phone opens no port. It connects only to private
  IPv4 candidates, and only after the signed handshake proves a roster key.
* **Exported components / deep links**: none added; the only import path is
  the scanned or pasted `WQS1…` text, parsed by `QrPayload.decode`.
* **Remote changes**: every envelope signature-checked against the roster and
  AEAD-opened before apply (package); snapshots only from a roster author or
  the pinned inviter.
* **Migration data loss**: one transaction (interruption test), additive
  statements only, file copy kept 14 days, content fingerprint identical
  before/after on all fixtures.

## Contract ambiguities met on Android (contract not changed)

* C1 = Windows A1 (code before approval).
* C2: 8.4 does not say which device uploads snapshots when no PC exists; the
  admin phone uploads (Windows rule "admin uploads").
* C3: 7.2 lists mDNS but not the service name; Windows' responder uses
  `_waraqatak._tcp.local`, so NSD looks for `_waraqatak._tcp`.
* C4: 11 does not define "confirmed by the server" for a client whose
  licence code keeps no timestamp; see D4.

## Open risks

* R1–R7 as on Windows (refund/custom paid; journal rebuild per page on large
  data; writes between restore and snapshot replaced; PC joins a phone only
  via relay; attachments; FIFO; founding re-averages costs).
* R8: native crypto is verified by the start-up self-test only on real
  devices; CI runs the pure-Dart path (vectors pass there). cryptography_flutter
  sends HMAC to the platform channel even on desktop hosts (no fallback), so
  `FlutterCryptography` can only be the global backend on a device; the app
  installs it only when `Platform.isAndroid` (Windows uses pure Dart, as its
  notes say). The Android plugin implements `hmac` natively.
* R9: targetSdk 37 needs the local-network permission flow (see above).
* R10: relay sync needs `sync.use` in `assets/elmahdi-services.json`; the
  committed key does not hold it, so internet sync stays off until the owner
  issues a key with `sync.use` (LAN works without it).
