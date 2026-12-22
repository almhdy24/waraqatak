# Real-device test plan: Android device sync 1.7.0 (contract v1.0.0-rc.2)

CI proves the logic on a Linux runner with the pure-Dart crypto backend and
sqflite_common_ffi. These checks need real phones, a real Windows PC and a
real shop network. Run them on an **internal testing** track build (signed
release, R8) before any production rollout. Use a **copy of a real-shaped
database** or synthetic data, never a customer's file.

Record for every run: phone model, Android version, build number, PC build,
network (router model, band), pass/fail, and the diagnostics report
(Sync screen → "تشخيص المزامنة" → "نسخ التقرير"). The report is redacted;
attach it as is.

## Devices

| Class | Example | Why |
|---|---|---|
| Low-end, Android 8–9, 2 GB RAM | Samsung Galaxy A10 / J7 | Oldest supported; slow storage; upgrade time |
| Mid, Android 12–13 | Samsung A23/A34, Redmi Note 11/12 | Most common in shops; MIUI battery limits |
| Current, Android 14–16 | Samsung A16/A55, Pixel 7+ | targetSdk 36 behaviour, predictive back |
| 32-bit ABI (armeabi-v7a) if any still in use | Older Tecno/Itel | Native crypto self-test on 32-bit |
| Windows PC | Windows 10 and 11 | LAN server, mDNS, firewall prompt |

## 1. Update and migration (every phone class)

| # | Steps | Expected |
|---|---|---|
| 1.1 | Install Play 1.6.2 (+38), create data (or restore a large synthetic `.waraq`), update to 1.7.0. | Screen "جاري تحديث بياناتك… لا تغلق التطبيق" appears at once; copy percentage moves; then the seconds counter moves; the app opens normally. All invoices, stock, balances identical (spot-check 5 documents, 3 product stocks, the cash balance). |
| 1.2 | Same with a small shop (< 1 MB). | Screen may flash briefly or not at all; no error. |
| 1.3 | Update with no data change since last open, open twice more. | No upgrade screen on later starts. |
| 1.4 | During 1.1 press Home, wait 30 s, come back. | Upgrade continued or finished; no crash. |
| 1.5 | During 1.1 swipe the app away from recents (or `adb shell am force-stop com.elmahdi.waraqatak`) while the seconds counter runs. Reopen. | Upgrade screen again, finishes; data identical to before the update. |
| 1.6 | Fill storage until free space < database size + 64 MB (`adb shell dd` a big file into `/sdcard`), then update. | No copy file in `databases/` (`adb shell run-as … ls databases`), upgrade finishes, diagnostics report shows `premigration_copy_skipped_low_space db_mib=… free_mib=…`. |
| 1.7 | Free space truly near zero (< 5 MB). | Either the upgrade finishes, or the failure screen shows "تعذّر تحديث البيانات" with retry and share; after freeing space, retry succeeds; data identical. Never a crash loop. |
| 1.8 | Back button on the upgrade screen. | Nothing happens (cannot leave mid-upgrade). |
| 1.9 | After 1.1, check `databases/`: `warqatek_free.db.pre-v67` and `.ok` exist. Set the clock +15 days, open the app. | Both files gone. |
| 1.10 | Phone-to-phone transfer (Android 12+ Smart Switch / Google transfer) after 1.1. | New phone has the database, not `*.pre-v67*`. |
| 1.11 | Upgrade timing: time from tap to main screen with a 100k-document synthetic file on the low-end phone. | Note the time; CI measured 3.2 s on a runner. Flag anything over 60 s. |

## 2. Linking and LAN sync

| # | Steps | Expected |
|---|---|---|
| 2.1 | PC founds, phone joins by scanning the QR on the same Wi-Fi. | Linked; first sync completes; data matches the PC. Report: `PC discovery: nsd` or `qr_address`. |
| 2.2 | Join by pasting the link text (no camera). | Same as 2.1 over the internet. |
| 2.3 | Screenshot while QR / 6 digits are shown. | Blocked (black or refused). |
| 2.4 | Phone sells, PC sells, both pay the other's invoice, stock count on PC. "Sync now" on the phone. | Both sides equal: stock, average cost, paid/remaining, journal balances. |
| 2.5 | Guest Wi-Fi / client isolation on the router. | LAN fails, internet sync takes over by itself (if allowed); help text shown on "If the phone cannot find the PC". |
| 2.6 | PC IP changes (reboot router). | Next sync finds the PC again (NSD or subnet probe); report shows the source. |
| 2.7 | Windows firewall prompt declined on the PC. | Phone falls back to the internet; no crash. |
| 2.8 | Router blocks multicast (mDNS). | Subnet probe finds the PC (unless battery saver is on). |

## 3. Internet (relay) and policies

| # | Steps | Expected |
|---|---|---|
| 3.1 | Phone on mobile data, "Sync over mobile data" off. | No relay session; status says waiting for Wi-Fi. |
| 3.2 | Turn the switch on. | Syncs over mobile data. |
| 3.3 | Battery saver on. | Automatic syncs every 10 min at most; "Sync now" still works; no subnet probe. |
| 3.4 | Airplane mode 2 days, make sales, reconnect. | Everything arrives; no duplicates. |
| 3.5 | Licence expired on the server (test licence). | Sync stops with the licence message; local work continues. |
| 3.6 | Remote flag `sync_enabled=false`. | Sync off, data kept, message shown. |

## 4. Crypto and platform

| # | Steps | Expected |
|---|---|---|
| 4.1 | Diagnostics report on each phone class. | `crypto self-test: platform backend passed` (or `fell back to pure Dart (step …)` — record which phones). |
| 4.2 | First full sync of a large shop (snapshot ≥ 32 MB). | UI stays responsive (scroll the sync screen while it runs). |
| 4.3 | Release build from Play (R8). | Linking, NSD, free-space check and diagnostics all work (no missing-class errors). |

## 5. Diagnostics page

| # | Steps | Expected |
|---|---|---|
| 5.1 | Open Sync → "تشخيص المزامنة". As a non-owner user. | Blocked (owner only). |
| 5.2 | "نسخ التقرير", paste into a notes app. | Text matches the screen. |
| 5.3 | "حفظ التقرير", pick Downloads. | `waraqatak-sync-diagnostics-YYYY-MM-DD.txt` saved. |
| 5.4 | Read the report line by line. | No customer/product names, amounts, phone numbers, licence key, full device ids, IP addresses or URLs; only the relay host. |
| 5.5 | From the failure screen (1.7), "مشاركة تقرير الأعطال". | Share sheet with the start-up report. |

## 6. Restore, rollback, leave

| # | Steps | Expected |
|---|---|---|
| 6.1 | Restore a `.waraq` backup on a linked phone. | Banner asks to sync before new invoices; after sync, data matches the PC. |
| 6.2 | "Undo linking" (rollback to the safety backup). | Data as before linking; not linked. |
| 6.3 | Unlink the phone from the PC. | Phone stops syncing, keeps its data, shows it was unlinked. |

## Exit criteria

All of 1.x and 2.1–2.4, 3.1–3.3, 4.1, 4.3, 5.x pass on at least one phone of
each class; no data difference in any run; no crash in Play Console pre-launch
report or Crashlytics for the internal build.
