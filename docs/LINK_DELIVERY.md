# Link delivery: no copying the link text (Android ↔ Windows)

When the shop data is on the phone, the PC joins the phone's group. Before,
the owner had to copy the phone's link text (`WQS1…`, ~90 characters) and
paste it on the PC. Now the link reaches the PC in one of two ways; the
pairing itself (contract 6.5) is unchanged, including the 6-digit comparison.

Shared code: `lib/sync/invite_delivery.dart`, **identical in both apps**
(plain Dart, depends only on `waraqatak_sync`). No relay change: it uses the
existing pairing slots (`sync/pair/post` / `pair/get`, slot `acc`: write-once,
deleted when read, 5 minutes on the server), unsigned, through each device's
own app (`waraqatak` / `waraqatak-windows`, one space via the Sync link).

## 1. Ticket QR (primary)

* PC ("Import my data from the phone") shows `WQD1` + base32(version 1,
  slot 16, X25519 public key 32, expiry u32 s), valid 2 minutes, a fresh key
  pair (not the device identity). It polls `pair/get(slot, acc)`.
* Phone ("Link a PC" → «مسح رمز الكمبيوتر») scans it, seals its link for that
  key (`SealedBox`, context `waraqatak-sync/v1/link-delivery`) and posts it to
  the slot.
* PC opens the box and continues exactly as with a pasted link.

## 2. Short code (secondary)

* Phone shows 10 Crockford base32 characters (50 bits; no I L O U), e.g.
  `7K4Q-M9XA-2C`, valid with the invite (2 minutes), single use.
* Both sides derive from the code (HKDF-SHA256, salt
  `waraqatak-sync/v1/short-code`): a key pair (info `keys`, 64 bytes of seeds)
  and the slot (info `slot`, 16 bytes). The phone seals its link to the
  derived key and posts it when the invite starts.
* PC: the owner types the code (case, spaces, dashes ignored; O = 0,
  I/L = 1); the PC derives the slot and key, reads and opens.

## Security

The relay only ever sees a sealed box. A ticket shown on the PC holds only a
public key and a random slot. A short code would have to be guessed online
within its lifetime against the relay's pairing limits (reads per rendezvous,
writes per installation). Either way the link alone does not link a device:
the phone owner approves the request and both screens compare the 6 digits.

## Verified

* Unit tests (both apps), widget tests (Android invite screen).
* Live on api.almhdy24.com, 2026-12-23: phone through `waraqatak` → PC through
  `waraqatak-windows`, ticket and short code, link intact, slot gone after one
  read, wrong code finds nothing.
