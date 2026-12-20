# Release checklist (Cloud SDK build)

Before building the release:

- [ ] **Enable trials for `com.elmahdi.waraqatak` in the console** (Licenses > Free trials, turn on, set the days and features). Otherwise a reinstall restarts the local trial.
- [ ] Console: the app `waraqatak` (platform Android, client id `com.elmahdi.waraqatak`) has the scopes `config.read`, `licenses.use`, `notices.read`, `events.write`, `crash.write`, and `feedback.write` for the Send feedback screen.
- [ ] Build with the real public key: `--dart-define=ELMAHDI_PUBLIC_KEY=ecp_...` (or replace `assets/elmahdi-services.json` with the file downloaded from the console).
- [ ] Issue a test device licence in the console and redeem it on a test phone; check that Pro unlocks and that "Copy my device fingerprint" produces 64 hex characters.
- [ ] On a phone that has a legacy licence installed, update in place and check that Pro stays unlocked with no network (`docs/LEGACY_LICENSE_UPGRADE.md`).
- [ ] Turn trials off in the console on a test phone: the app must still start and use the local trial with no error shown.
- [ ] Play Data safety form and privacy policy updated (`docs/DATA_SAFETY_NOTES.md`).
- [ ] `tool/check_play_compliance.sh` (run with `bash`) says OK.
- [ ] CI green on the release branch (`flutter test` runs there; it cannot run on the Termux phone).
- [ ] Push is off unless Firebase was added (`docs/CLOUD-SDK-MIGRATION.md`, "Push (inert)").
