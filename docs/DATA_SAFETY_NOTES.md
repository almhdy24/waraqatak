# Data safety notes (Google Play Data safety and privacy policy)

What the Cloud SDK features send. Fields only; no values. Transport is HTTPS to `api.almhdy24.com`. The server also sees the IP address of the request, like any web server (rate limiting).

## Licence activation and re-check (existing behaviour, new backend)

| Field | What it is |
|---|---|
| `X-Project-Key` | the app's public client key (not user data) |
| `X-Installation-Key` | random 64-hex secret created once per installation |
| `X-Hardware-Fingerprint` | SHA-256 of project, environment and the Android device id (never the raw id) |
| `code` | the one-time `lic_` activation code (only when activating) |
| device name (optional) | the phone model, only if the app passes it on redeem |

## Server trial (new)

Same headers as above (`X-Installation-Key`, `X-Hardware-Fingerprint`). No body fields. The server answers with the trial dates; it uses its own clock.

## Send feedback (new, user-initiated)

| Field | Required | Notes |
|---|---|---|
| `kind` | yes | problem, idea, question or other |
| `message` | yes | text typed by the user (up to 4000 bytes) |
| `app_version` | yes | for example `1.6.2+36` |
| `platform` | yes | `android` |
| `locale` | yes | `ar` or `en` |

Plus the installation key header: a random per-install value (the server keeps only a hash of it) that is the device identifier used so the reply reaches this device. No email address, account, business data or attachments are sent by the app.

## Support replies (user-initiated follow-up of feedback)

After feedback was sent, the app asks the server for the replies to that installation's tickets (`GET .../feedback/mine`).
It sends only the public key and the installation key headers, and no body. The server returns the user's own tickets and
the owner's public replies. The ticket ids and a shortened copy of the user's own text are kept on the device.

## Push notifications (in this build, off until the user allows notifications)

The build includes Firebase Cloud Messaging. After the Android 13 notification permission is given, the app registers its
FCM token with the cloud: `token`, `platform` (`android`), `app_version` and `locale`, plus the installation key header.
The Firebase SDK itself keeps a Firebase installation id on the device and talks to Google. Delivery on a real phone is
not yet tested.

## Analytics events and crash reports (optional, off by default)

Only when the user turns on the analytics switch in Settings: event names from a fixed list of 39 (see `docs/ANALYTICS.md`),
no values, no ids, no text. Names are sent to the Elmahdi Cloud API, nowhere else. Crash reports (sanitized exception type
and message, stack trace, app version, platform) follow the diagnostics setting. The sanitizer strips paths and identifiers.

## What to declare in Play Console > Data safety

| Data type | Collected | Shared | Purpose | Optional |
|---|---|---|---|---|
| Device or other IDs (installation key, hashed device fingerprint, FCM push token, Firebase installation id) | yes | the Firebase part is processed by Google | App functionality (licensing, trial, push), fraud prevention | licences need the first two; push is optional |
| Other in-app messages / user-generated content (feedback text) | yes | no | App functionality, developer communications | yes |
| App activity: app interactions (event names) | yes | no | Analytics | follows the app's analytics setting |
| App info and performance: crash logs, diagnostics, app version | yes | no | Analytics, app functionality | follows the app's diagnostics setting |

Also declare: data is encrypted in transit; users can ask for deletion by emailing the support address in the app (feedback tickets can be deleted by the owner in the console).

## Privacy policy must say

- A random installation key and a one-way hash of the device identifier are sent to check the licence and to stop a free trial being restarted by reinstalling.
- Feedback sent from the app contains the text the user types, its type (problem, idea, question or other), the app version, the platform, the language and the install key header (a random per-install value, stored on the server only as a hash) that lets the reply reach this device. No email address is asked for or collected.
- Crash and event data hold no customer or business data.
- Where the data is stored (Elmahdi Cloud server, project `waraqatak`), how long, and how to request deletion.

## What you must update in the Play Console and the privacy policy

Data safety form:

1. **Device or other IDs**: collected. Purposes: App functionality, Fraud prevention. Add that push uses an FCM token and
   a Firebase installation id (Google processes them as a service provider; declare it as shared only if Google's policy
   for your form version asks you to).
2. **Other user-generated content**: feedback text (optional), collected, not shared.
3. **Email address**: not collected. Answer "No" for it. (The feedback form has no email field since 1.6.2 build 37.)
4. **App activity (in-app actions)**: event names, optional (off by default), not shared.
5. **App info and performance (crash logs, diagnostics)**: optional (diagnostics setting), not shared.
6. Data is encrypted in transit. Deletion on request: by email to the support address in the app; feedback tickets are
   deleted by the owner in the console.
7. **Notifications permission** (Android 13+): add a line that notifications are optional and can be refused.

Privacy policy:

- Name the install key and the one-way device hash (licences, stopping a trial restarting after reinstall).
- Say that feedback, and the owner's replies to it, are stored on the owner's server and shown back in the app.
- Say that analytics is optional, off by default, names only, and that crash reports follow the diagnostics setting.
- Say that push notifications use Firebase Cloud Messaging and need the user's permission.
- Do not describe where or how to buy anything in these texts.
