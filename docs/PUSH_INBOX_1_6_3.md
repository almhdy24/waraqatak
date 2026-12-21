# Saving pushes in the in-app inbox (plan for 1.6.3)

Status: design only. No code changed, 1.6.2 is untouched. Nothing here was run on a phone.

## Problem

In 1.6.2 a push is only a system notification. `lib/services/cloud/firebase_push.dart` registers the token (line 28)
and nothing else: there is no handler for incoming messages, so a push never reaches `cached_notifications`. When the
user dismisses it, it is gone, and a push received while the app is open shows nothing at all.

## What the platform does today (read-only, `elmahdi-fresh`)

| Fact | Where |
|---|---|
| A push has `title` (160 bytes), `body` (1200 bytes), `data` (up to 20 string keys, 1800 bytes), `link`, `ttl`, `priority` | `api.almhdy24.com/app/Cloud/PushAdmin.php:18-22`, `message()` at 156 |
| A sent push is one `push_messages` row with a random 32-hex id; that id is **not** put in the FCM payload | `PushAdmin.php:216` `send()`, row inserted at 240; `Fcm.php:102` `payload()` builds `notification` + `data` + `link` only |
| The audience can be `all`, `topic`, `platform`, `version`, `account` or `installation` | `PushAdmin.php:67` `audience()` |
| An in-app message is a `notices` row made by the owner action `notify` (title 120 bytes, body 1500 bytes, 1 to 90 days, at most 500 per project) | `api.almhdy24.com/app/Cloud/Platform.php:92-97` |
| The app reads notices with `GET .../notices?after=<id>`: active, not expired, **for every user of that app**, 30 per call | `api.almhdy24.com/app/Controllers/Gateway.php:217` |
| The owner can withdraw a notice | `Platform.php:80` (`withdraw`) |
| **Nothing links a push to a notice.** The console push form (`panel.almhdy24.com/src/components/PushPanel.vue`) has title, message, link, lifetime, priority and data rows, and no "also show in app" option. The two features are separate today. | `PushPanel.vue:14` (`form`), `Notifications.vue:22` (Publish message) |

In the app the notices already flow into the inbox: `AppOpsService.syncInbox` (`lib/services/app_ops_service.dart:227`)
runs at launch (`unawaited(syncAll())`, line 117) and on every open or refresh of the notifications screen with
`force: true` (`notifications_inbox_screen.dart:63`). Rows are keyed by the notice id (positive int) and de-duplicated
there (`cachedIds.contains`, line 267); a deleted item stays deleted through the tombstone list; unread count is
recomputed at line 280.

## Option A: the server also publishes an in-app message

When a push is sent from the console, the same title and body are also published as a notice, so the inbox fills from
the server whether or not the app was running when the push arrived.

What is missing, and what to change (backend and console, deployed by the owner):

1. `push-send` accepts an optional `notice: {days: 1..90}`. In the same `guard()` transaction that inserts the
   `push_messages` row (`PushAdmin.php:238-243`) it inserts the notice (same insert as `Platform.php:96`), reads its id,
   and adds `data.notice = <id>` to the stored message data. `Fcm::payload` already sends `data`, so no change there.
   Continue chunks reuse the stored data, so every chunk carries the same id.
2. Limits: the notice title is 120 bytes but a push title may be 160, so when the option is on the composer and the API
   enforce 120. Body 1200 is below 1500. The shared 500-notices cap (`notice_limit`) applies.
3. **Audience:** a notice is visible to every user of the app, so the option is allowed only for the audience `all`. For
   `topic`, `platform`, `version`, `account` and `installation` it is disabled in the form and refused by the API
   (`invalid_audience`-style error), otherwise a message meant for one person would be readable by everyone.
4. `PushPanel.vue`: a checkbox "Also show in the app inbox" plus "Keep for (days)", shown only for audience All, with the
   120 byte title check. `docs/PUSH.md`, the API doc and the tests are updated in the same commit.
5. Withdrawing the in-app copy stays the existing Withdraw action. A sent push cannot be recalled (only cancelled while
   sending).

**Duplicates:** there is one identity, the notice id. The app already stores notices by that id, so the push and the
inbox row cannot become two items however many times the app syncs. The id in `data.notice` is used only to open the right
item.

Cost: backend and console change (small) and an owner deploy. Existing clients need nothing to see the inbox rows.

## Option B: the app stores the push itself

| Piece | What it needs | Problem |
|---|---|---|
| Foreground handler (`FirebaseMessaging.onMessage`) | write an inbox row from title and body | needs a stable id to avoid duplicates; the push message id is not in the payload today (see table), so the server must add it, or the owner must type a data key |
| Tap handler (`onMessageOpenedApp`) and cold start (`getInitialMessage`) | same | same, and the handler only runs if the user taps |
| Background handler (`FirebaseMessaging.onBackgroundMessage`) | top-level `@pragma('vm:entry-point')` function, its own isolate, must initialise Firebase, may touch only light storage (`SharedPreferences`, not the SQLite helper, to avoid locking the main isolate's database) | **Android runs it for data-only messages.** Our payload always has a `notification` part (`Fcm.php:108`), so in the background or when the app is closed the system tray shows it and this handler is not called (FlutterFire documents this; to be confirmed on a device). Using it would need data-only pushes plus the app drawing the notification itself (a local notifications package, channels, more permissions), a much bigger change. |

Worked as an app-only store, B misses every push that is not tapped while the app is closed, which is the common case.

## Recommendation

**A plus the cheap parts of B, with the notice id as the only identity.**

- Server (A): the checkbox and API option above, audience All only.
- App, cheap handlers that **do not store push content**, they only trigger a refresh:
  - `onMessage` (app open): call `AppOpsService.instance.syncInbox(force: true)`, then show a short in-app banner with the
    push title using the project's snackbar helper, with an action that opens the notifications screen.
  - `onMessageOpenedApp` and `getInitialMessage()` (tapped in the background, or opened a closed app): open the
    notifications screen after a forced sync; if `data.notice` is present, open that item's detail.
  - No background handler. It would not run for our payload (above), and adds an isolate and a second writer to storage
    for no gain.
- The inbox row always comes from the notices route, so the earlier B duplicate problem does not exist.
- Pushes sent without the checkbox, or to a targeted audience, stay system-notification only. That is a deliberate,
  documented limit: only broadcasts are kept.

## Behaviour

- **Unread:** the new row is unread (`is_read = 0`); the badge counts it (`refreshUnreadCount`, line 280). Opening it marks it read.
- **Delete:** swipe or select and delete as for any item; the tombstone stops it returning on the next sync. Withdrawing a
  notice on the server removes it from devices at the next complete sync (existing behaviour).
- **No category badges:** the row is a plain notice (title, text, date, chevron). A push title is not shown with any chip.
- **Expiry:** the row disappears after the "keep for" days like any notice.
- **Offline:** if the app cannot sync when the push arrives, the row appears at the next successful sync. The system
  notification was already shown.

## Android 13+ notification permission

1.6.2 calls `requestPermission()` at every start (`firebase_push.dart:27`), so a new user is asked on the first launch with
no explanation. For 1.6.3:

1. Do not ask at launch. Ask when it matters: after the first successful activation or the first sent feedback (a reply
   is coming), or from a Settings row "Notifications".
2. Show one short explanation first (what will be sent, that it is optional), then the system prompt.
3. Denied: keep the app fully working, show the Settings row as off with a line that explains how to enable it. If the
   system will not show the prompt again, offer "Open system settings".
4. Register the token regardless; if the user turns notifications off in the app, call the existing opt-out
   (`PushService.disable`, which uses the platform's `preferences` route) so the server stops targeting the installation.
5. Update `docs/DATA_SAFETY_NOTES.md` only if the data sent changes; it does not.

## Manual test plan (real phone, after the owner deploys the backend change)

Setup: the 1.6.3 build installed, Firebase service account saved and tested in the console (prod), notifications allowed,
the app opened once so the device shows in Notifications, Push, Devices.

1. **Closed app:** force-stop the app. In the console send a push to audience All with "Also show in the app inbox" on,
   keep for 3 days. Expected: the system notification appears. Open the app from the launcher, not the notification:
   within a few seconds the inbox shows the item, unread, badge 1.
2. **Tap while closed:** repeat, then tap the notification. Expected: the app opens on the notifications screen with the item.
3. **App in the background:** send, tap. Same result, and exactly one item.
4. **App open:** send. Expected: no system notification, an in-app banner with the title, and the item in the list.
5. **No duplicates:** pull to refresh several times and restart the app. Still one item.
6. **Unread and delete:** the badge drops when you open it; delete it, refresh and restart: it does not return.
7. **Checkbox off:** send a push without it. Expected: system notification only, no inbox row.
8. **Targeted audience:** choose platform or installation: the checkbox is disabled in the console.
9. **Withdraw:** withdraw the notice in the console; after a refresh and a restart the item is gone from the phone.
10. **Offline:** airplane mode, send the push from another device, open the app offline (nothing new, no error), go online,
    refresh: the item appears.
11. **Permission (Android 13+):** fresh install: no prompt at launch; the explanation then the system prompt appear at the
    chosen moment; deny it and check the Settings row and "Open system settings"; allow it and check delivery.
12. Read the screen in Arabic and English: no category badge anywhere, Western digits.

## Not in this plan

Rich notifications, images, channels, local notification scheduling, a background handler, iOS.
