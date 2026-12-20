# Plan for the uncommitted work on `feat/analytics-sdk` (read-only report)

Nothing in `~/projects/waraqatak` was touched. Compared on 22 Dec 2026: the working tree of `feat/analytics-sdk` (based on `ad796e9`) against `main` (Cloud SDK 2.3.0).

`git diff --stat` of the working tree: 5 files changed, 137 insertions, 22 deletions, plus 1 untracked file.

| File | What your edit does | Still relevant? | Conflict with main |
|---|---|---|---|
| `lib/screens/activation_screen.dart` | only `dart format` line wrapping (`git diff -w` shows the same hunks; no new logic) | **obsolete**: take main's | yes (main changed activation code) |
| `lib/screens/settings_screen.dart` | adds a "Backup and restore guide" tile that opens the online help | **relevant** | yes, near the same list as the new Send feedback tile |
| `lib/localization/app_localizations.dart` | adds `backupHelpTitle`, `backupHelpSubtitle`; changes the spelling in one price string | the two strings are relevant; check the spelling change by hand | yes (main touched this file) |
| `pubspec.lock` | one package `1.2.0` to `1.3.0` | **obsolete**: take main's, then run `flutter pub get` on a normal machine | yes |
| `test/showcase/showcase_test.dart` | wider showcase coverage (imports, phone size, mocks) | relevant, independent of the cloud work | possible |
| `test/showcase/help_example_test.dart` (untracked) | help-example screenshots test | relevant, new file | none |

The analytics SDK work on this branch itself (`feat/analytics-sdk`, commits after `a6990f7`) is replaced by the Cloud SDK on main: do not merge it.

## Exact steps (run them yourself; none were run)

```sh
cd ~/projects/waraqatak
git switch feat/analytics-sdk
git stash push -u -m "owner wip before cloud merge"          # saves the 5 edits and the untracked test
git tag archive/feat-analytics-sdk feat/analytics-sdk         # keeps the old branch reachable
git switch -c wip/backup-help main                            # new branch from the merged main

# bring back only what is still relevant, with a 3-way merge
git stash show -p stash@{0} -- lib/screens/settings_screen.dart lib/localization/app_localizations.dart test/showcase/showcase_test.dart | git apply --3way
git checkout 'stash@{0}^3' -- test/showcase/help_example_test.dart   # the untracked file lives in the stash's third parent

# do NOT take: activation_screen.dart (format only) and pubspec.lock (main's version stays)
git status          # resolve any <<<<<<< markers in settings_screen.dart / app_localizations.dart
```

After that, on a normal machine: `flutter pub get`, `flutter test`, then commit as `docs: backup help tile` and open a pull request. When satisfied, drop the old stash with `git stash drop` and, if you no longer need the old branch, `git branch -D feat/analytics-sdk` (the tag keeps it).
