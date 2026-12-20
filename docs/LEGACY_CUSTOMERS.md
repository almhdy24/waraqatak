# Legacy customers (old licensing server)

## What was searched

Read-only search of every folder under `~/projects` (22 Dec 2026) for exports, dumps, CSVs and databases of the retired licence server (Elmahdi Pay, `api-payments`).

Result: **no customer or licence data was found.**

| Location | Finding |
|---|---|
| `api.almhdy24.com/writable/database/app.db` | development database, last changed 16 Nov 2026. `licenses` table: 0 rows. `orders`: 0 rows. Only `products` (2), `settings` (6), analytics project and keys (2 each) have rows. |
| `api.almhdy24.com/writable/backups/*.db` | 64 backups (18 Oct to 18 Dec 2026): `licenses` + `orders` = 0 rows in every readable backup. |
| `api-payments/dev/*.sql`, `api-*/dev|rollback/*.sql` | schema migrations only. |
| `api-payments/seeds/02_waraqatak.sql` and copies | seed for the product row, not customers. |
| `elmahdi-fresh/private/archive/02-restore-waraqatak.sql` | 6 INSERT statements (project restore for the cloud), no customers. |

The real customer records, if any, lived on the live old server only. That server was not touched and is not reachable from here. Because nothing usable was found, no bulk-issue script was written.

## What legacy customers experience

See `docs/LEGACY_LICENSE_UPGRADE.md`: a customer who already has an active legacy licence keeps Pro until its end date. A reinstall or a new phone needs a new cloud code.

## Manual tracking template

Keep one row per customer who contacts you. Do not keep full old keys; a masked tail is enough.

| Date | Customer | Contact (not in git) | Old key (last 4) | Old end date | Device fingerprint (64 hex, if pinned) | New cloud licence id | Code sent (date) | Redeemed (date) | Notes |
|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | |

Steps for each row:

1. Ask for the phone's fingerprint (Licence screen > Copy my device fingerprint) only if you want a pinned licence.
2. Console or the license admin panel: Issue licence, mode Device, hardware Pinned (1 seat) or Bind on redeem, features `pro`, days = the remaining days of the old licence (or permanent for a lifetime one).
3. Send the one-time `lic_` code (valid 24 hours; Invite creates a new one).
4. Record the licence id and the dates above.

If you later find an export of the old server, give it to the Node.js license admin tooling as a CSV (`customer, fingerprint, remaining_days`) and bulk-issue with a dry run first.
