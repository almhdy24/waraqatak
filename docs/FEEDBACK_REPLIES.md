# Feedback replies inside the app

## Problem

Feedback was one way. A reply written in the console never reached the person, unless they had left an email and the
owner had mail set up (the form no longer asks for an email).

## Findings (read-only)

- **Sending today:** `FeedbackService.send` (`lib/services/cloud/feedback_service.dart`) calls `CloudFeedback.send`
  with the typed text, its type, app version, platform and language. The API answers `{id, kind, status, ...}`;
  the app already got the ticket id back (`FeedbackResult.ticketId`) but threw it away.
- **Identity:** the server finds a person's tickets by an HMAC of the installation key, a random 64-hex secret kept in
  secure storage (the same key licences and push use). The "device id" the console shows is that HMAC, not a guessable
  short id. The raw key never leaves the phone except as the `X-Installation-Key` header.
- **SDK:** Cloud SDK 2.3.0 already has `CloudFeedback.mine()` (`packages/elmahdi_cloud/lib/elmahdi_cloud_feedback.dart`):
  `GET .../apps/{app}/feedback/mine`, newest first, each ticket with `replies:[{n, created, body}]`.
- **API** (`elmahdi-fresh/api.almhdy24.com/app/Cloud/Feedback.php`, `mine()`): returns only tickets whose stored
  installation HMAC equals the caller's (or the signed-in account's). Reads are limited to 20 calls per installation per
  minute. A reply written with `feedback-reply` in the console is public and is stored in `feedback_replies`, so it is
  returned there. Auth is the public key plus the installation key, the same as `send`.
- **Verdict:** nothing is missing on the server or in the SDK. No new endpoint and no `feat/feedback-replies-api`
  branch were needed. Nothing in `elmahdi-fresh` was changed.

## Design

1. After a successful send the app stores the ticket id in `SharedPreferences` (`feedback_ticket_ids`, at most 20).
   Its only job is a gate: a person who never sent feedback never triggers a request. (`mine()` itself finds tickets
   by installation key, so the ids are not sent anywhere.) No database schema change.
2. `AppOpsService.syncInbox` (runs at launch, when the notifications screen opens, and on pull to refresh or the refresh
   button) now ends with `syncFeedbackReplies()`. No timer, no background service. The existing 
   `minInboxSyncInterval` throttle applies unless the user forces a refresh.
3. Each reply becomes a normal inbox row in `cached_notifications`:
   - `server_id` = `feedbackReplyBase - (first 8 hex digits of the ticket id * 256 + reply number)`; always at or below
     -2^40, so it cannot meet server notices (positive) or the licence alerts (-101 to -108);
   - `title` empty; the screen words it "Reply to your feedback" in the current language;
   - `body` = the reply text, `published_at` = the reply time, unread until opened, deletable (a tombstone stops it
     coming back);
   - `target_audience` = `feedback:<ticket id>`, which the detail view uses to find the user's original text.
   The legacy NOT NULL `category` column gets a constant empty string; nothing reads it.
4. The detail sheet shows the user's original message (first 300 characters, kept in `SharedPreferences`
   `feedback_originals`) above the reply. No category badge or type chip anywhere.
5. The feedback form has one more helper line saying replies appear in the notifications screen.
6. Errors: 404 or unsupported, offline, timeout, server error and every other failure are silent. The cached list keeps
   loading and the notices sync is never affected (`FeedbackRepliesStatus`).

## Side fix

`syncInbox` deleted every cached row that the server list did not contain, including local rows. It now deletes only
positive ids, so licence alerts and feedback replies survive a complete sync.

## Privacy

The lookup sends the same two headers as the send (`X-Project-Key`, `X-Installation-Key`) and no body. It adds no data
type, so `docs/DATA_SAFETY_NOTES.md` is unchanged. The sentence on the form (only the text, app version and language are
sent) stays true.

## Tests

`test/services/feedback_replies_test.dart` (ids, local storage, parsing, unread logic, 404 or offline, no category) and
one case in `test/services/app_ops_cloud_test.dart` (a complete sync keeps local rows). No SQLite, no native plugins.
