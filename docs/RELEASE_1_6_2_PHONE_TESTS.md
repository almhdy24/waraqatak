# Release 1.6.2: manual checks on a real phone

Nothing here was run on a device by the build tools. Do these with the APK from the "Build Release APKs" job
(artifact `app-release`) or the AAB (`app-bundle`).

## Before you start (owner, once)

- Console: the `waraqatak` app has the scopes `config.read`, `licenses.use`, `notices.read`, `feedback.write`,
  `events.write`, `crash.write` (and `push.register` only for the push check below).
- Console: Licenses is switched on for the project. You can issue a `lic_` code (console or `license-admin`).
- Have the support channels from the About page in mind: error messages send people there.

## 1. A legacy license survives the update

1. On a phone that has the **published** version with an old activated key, note Settings, License: status, type, end date.
2. Install the new APK over it without uninstalling.
3. Open Settings, License. Expected: same status and end date, still licensed, and Pro features still open.
4. Turn on airplane mode, close and reopen the app. Expected: still licensed.
5. Fail if the licence shows as expired, revoked, or asks for a key.

## 2. Activation messages

Use a phone with no active licence (a second phone, or a fresh install). Read each message; each should say what happened
and what to do, in calm Arabic, with Western digits.

1. **New key:** issue a `lic_` code in the console (hardware mode off). Paste it, tap Activate. Expected: success and Pro unlocked.
2. **Wrong key:** type `lic_` plus 48 random letters from a to f, or change a letter of a real key. Expected: "this key is not valid..." with the tip to copy it fully or contact support.
3. **Used key:** try the key from step 1 on a second phone. Expected: "already linked to another device" and the tip about changing phones.
4. **Old formats:** type `ABCD-EFGH-IJKL`. Expected: "not valid" (no mention of a long key).
5. **Pinned key (optional):** issue a key pinned to another device's fingerprint. Expected: "issued for a different device".
6. **Revoked licence (optional):** revoke a licence in the console, then redeem its code. Expected: "ended or cancelled".
7. Check the hint under the key box and the "License and device details" section: no mention of transfer terms; it says a
   new phone or reinstall needs a new key from support, and what the device fingerprint is for. "Copy my device
   fingerprint" works.

## 3. Feedback and the reply

1. Settings, Send feedback, type "Other", write a short message, send. Expected: sent. The form has no email field and its helper text lists what is sent (message, type, app version, operating system, language, a device identifier) and says replies appear in the notifications screen.
2. Console, Feedback: the message is there (version 1.6.2, language ar).
3. Reply from the console (leave "notify by email" as it is).
4. On the phone open Settings, Announcements and notifications, then pull to refresh. Expected: a new item "رد على ملاحظتك" with your reply text and date and an unread dot.
5. Open it. Expected: your original message above the reply, the dot disappears, the unread counter drops.
6. Delete it and refresh: it must not come back.

## 4. No category badges

Open Announcements and notifications. Expected: each row shows title, text preview, date and the chevron only; no badge, no
colour label and no lock text, including any licence alert. Publish a message from the console and check it looks the same.

## 5. Offline

1. Airplane mode. Open the app: it works, the notification list loads from the cache with no error message.
2. Pull to refresh: nothing breaks and no raw error text.
3. Try to activate a key offline. Expected: the message says activation needs the internet and that an already active licence works offline.
4. Send feedback offline: a calm "no connection" message.

## 6. Analytics consent

1. Settings: the analytics switch is **off** on a fresh install. Use the app for a minute and open the console, Analytics: no new event names from this phone.
2. Turn the switch on, open the four tabs, create an invoice, put the app in the background. In the console (Analytics, events) these names should appear within a minute: `app_opened`, `screen_*`, `session_end`, `ms_first_*` (first time only).
3. Turn it off. Use the app: no new names. The queue is dropped.

## 7. Push (not announced as working)

Only if you saved the Firebase service account in the console (Providers, prod, Test passes): allow notifications, open the app once, check Notifications, Push, Devices, send one test to that device. Report the result; do not tell users push works until this passes.

## Result log

| Check | Date | Phone / Android version | Result |
|---|---|---|---|
|  |  |  |  |
