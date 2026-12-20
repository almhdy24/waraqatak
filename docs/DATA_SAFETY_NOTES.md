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
| `contact` | no | an email address, only if the user types one |
| `app_version` | yes | for example `1.6.1+35` |
| `platform` | yes | `android` |
| `locale` | yes | `ar` or `en` |

Plus the installation key header. No account, no business data, no attachments are sent by the app today.

## Analytics events and crash reports (migrated)

Event names only (allow-listed in `analytics_service.dart`, no values). Crash reports: sanitized exception type and message, stack trace, app version, platform. The app's sanitizer strips paths and identifiers.

## What to declare in Play Console > Data safety

| Data type | Collected | Shared | Purpose | Optional |
|---|---|---|---|---|
| Device or other IDs (installation key, hashed device fingerprint) | yes | no | App functionality (licensing, trial), fraud prevention | no (needed for licences) |
| Email address | yes, only if typed in feedback | no | App functionality (replying to the user) | yes |
| Other in-app messages / user-generated content (feedback text) | yes | no | App functionality, developer communications | yes |
| App activity: app interactions (event names) | yes | no | Analytics | follows the app's analytics setting |
| App info and performance: crash logs, diagnostics, app version | yes | no | Analytics, app functionality | follows the app's diagnostics setting |

Also declare: data is encrypted in transit; users can ask for deletion by emailing the support address in the app (feedback tickets can be deleted by the owner in the console).

## Privacy policy must say

- A random installation key and a one-way hash of the device identifier are sent to check the licence and to stop a free trial being restarted by reinstalling.
- Feedback sent from the app contains only what the user types, the optional email, the app version, platform and language.
- Crash and event data hold no customer or business data.
- Where the data is stored (Elmahdi Cloud server, project `waraqatak`), how long, and how to request deletion.
