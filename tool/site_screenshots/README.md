# Website screenshots

Real screenshots of the app for the Waraqatak website, taken on an Android
emulator in `.github/workflows/site-screenshots.yml` (manual trigger only).

- `shop.json` and `expected.json` are copied from the website repo
  (`almhdy24/waraqatak-site`, `demo/`). Do not edit them here.
- `test_driver/site_shots.dart` is the screenshot entry point (debug builds
  only, outside `lib/`). `test_driver/site_shots_test.dart` drives it.
- The seed goes through the app's services, one day at a time, with the
  emulator clock set to each day. Before any screenshot the app's own totals
  are compared with `expected.json`; any difference stops the run.
