# License flows in the Elmahdi Cloud system

Sources read (read-only): `~/projects/elmahdi-fresh/docs/API.md` (licenses section), `docs/LICENSING.md`,
`api.almhdy24.com/app/Cloud/Licensing.php`, `sdk/dart/lib/elmahdi_cloud.dart` (`CloudLicenses`),
`license-admin/README.md`, and this repo's `docs/LEGACY_LICENSE_UPGRADE.md`.

## What the new system supports

| Operation | Who | Endpoint (under `/api/v1/projects/{project}/envs/{env}/apps/{app}/`) |
|---|---|---|
| Redeem a one-time code | app (public key) | `licenses/redeem` (`CloudLicenses.redeem`) |
| Check what this installation holds | app | `licenses/check` (`CloudLicenses.check`) |
| Free trial start / status | app | `licenses/trial/start`, `licenses/trial/status` (`CloudTrialAuthority`; used only when the owner enables trials for the app) |
| Issue, invite (new code), extend, revoke, cancel, release a seat, list, events, trial reset | owner only (server key with `licenses.manage`: console or `license-admin`) | `licenses/admin/{action}` |

- The app has **no** call to release, transfer, deactivate or unbind. Release is owner-only (`release` with `id` and `seat`).
- A redeem code is `lic_` + 48 lowercase hex characters. It is single use and valid for 24 hours after it was issued
  or re-issued (`invite`). The app accepts nothing else (`ActivationService.codeFormat`).
- Hardware modes (set when the owner issues the licence): `off`, `required` (a device is bound at redeem) and `pinned`
  (one seat, tied to a fingerprint the owner typed in). A seat count is 1 to 25; pinned is always 1.
- Fingerprint = SHA-256 of `["ec-hardware-v1", project, environment, deviceId]`, sent as `X-Hardware-Fingerprint`.
  The app can copy it (`DeviceFingerprintTile`). The raw device id never leaves the phone.
- Duration: `days` 0 is permanent; otherwise a timed licence. `extend` and `revoke` exist; revoke is final.
- The license admin tool (`license-admin/`, Node.js) issues the same `lic_` codes: Issue, replacement code, Extend,
  Release device, Cancel code, Revoke, list and events. It issues no long signed keys and no short `XXXX-XXXX-XXXX` codes.

### API errors the app can see on redeem

| Code (status) | Meaning | Reason the app cannot tell apart |
|---|---|---|
| `invalid_invite` (403) | No usable code: wrong, already used, older than 24 hours, revoked or cancelled | the API answers all of these the same way on purpose |
| `hardware_mismatch` (403) | Licence is pinned to another device | |
| `seat_limit` (409), `already_bound` (409), `claimed` (409), `stale` (409) | Every seat is taken, or another device just took it | |
| `inactive_license` (409) | The licence is revoked, cancelled or expired | |
| `auth_required` (401), `installation_required`, `fingerprint_required`, `disabled` (403) | Account licence, missing install data, or Licenses switched off | owner or build problem, not the user's |
| 429 | Too many attempts | |
| 5xx, no connection, bad reply | Server or network | |

## Scenarios

| Scenario | App before this change | New system | App now |
|---|---|---|---|
| Activate with a `lic_` code | Works | Supported | Same; success text unchanged in meaning |
| Activate with the old short code or a long signed key | Hint still offered both formats; the app rejected them with a generic message | Not accepted | Hint shows only the `lic_` code; any other text is "not a valid key" with a tip to ask support for a new one |
| Invalid, used, expired or cancelled code | One text: "invalid or expired" | `invalid_invite` hides which | One honest text listing the possible causes, then support |
| Already used on another device | Same generic text | `seat_limit`, `already_bound` | Own text: works on one device, ask support if the phone changed |
| Wrong device (pinned) | Same generic text | `hardware_mismatch` | Own text: key is for another device, send the fingerprint to support |
| Licence revoked or ended | Same generic text | `inactive_license` | Own text: ended or cancelled, contact support |
| Needs support (account licence, Licenses off, missing data) | Same generic text | `auth_required`, `disabled`, ... | Own text: cannot be done from the app, contact support |
| Too many attempts | Wait text | 429 | Same, shorter |
| No internet / server error | "Could not reach the server" | n/a | Says activation needs internet and that an active licence works offline |
| Reinstall or new phone | "Remove key" button promised the key could be entered again | The code was single use; a new code is needed | Details text says a new key from support is required; the remove button is gone |
| "Remove key from this device" | Called `ActivationService.deactivate`, which always returned false and showed "could not release on the server" | No client release exists | Entry point and `deactivate` deleted. Removing a key would lose the licence because the code cannot be reused |
| Legacy licence still active | Honoured offline until its own expiry; never sent to the cloud | Not in the cloud | Unchanged. No network call, no release, no revoke |
| Free trial | Server trial when the owner enabled it, otherwise the local 14-day trial (`CloudTrialAuthority` returns null) | Server trial exists, per app | Unchanged |

## Not supported (so not offered)

Transfer, self-service release, deactivate, rebind, long signed keys, short codes, buying or paying inside the app.
For all of these the only path is: the user contacts support (About page), the owner releases the seat or issues a new
`lic_` code in the console or `license-admin`.
