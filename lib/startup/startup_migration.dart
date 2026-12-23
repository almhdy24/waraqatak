import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

import '../database/database_helper.dart';
import '../localization/app_localizations.dart';
import '../localization/sync_strings.dart';
import '../sync/sync_diag_events.dart';
import '../sync/sync_diagnostics.dart';
import '../sync/sync_migration_safety.dart';
import '../widgets/app_snackbar.dart';

/// Opens the database at start-up (ANDROID_SYNC_NOTES.md "Start-up
/// upgrade").
///
/// * No upgrade pending: opens as before, no extra screen.
/// * Upgrade pending (e.g. 66 -> 67): a progress screen is shown at once
///   (`runApp`) and stays alive while sqflite runs the upgrade on its own
///   worker thread; the copy stage shows real progress, the upgrade stage an
///   animated indicator and the seconds elapsed. Killing or backgrounding
///   the app is safe: the upgrade is one transaction, and the next start
///   shows the screen again and runs it again.
/// * Failure: the transaction rolled back, so the file is as it was. A
///   failure screen explains it in plain Arabic, offers to retry and to
///   share a redacted report; the app never loops crashing.
///
/// Completes once the database is open; never completes while the owner
/// stays on the failure screen.
abstract final class StartupMigration {
  static const String fileName = 'warqatek_free.db';

  /// Tests replace how the database is opened and where it lives.
  static Future<Object?> Function() openDatabase = () => DatabaseHelper.instance.database;
  static Future<String> Function() databasePath = () async => p.join(await getDatabasesPath(), fileName);
  static void Function(Widget app) runner = runApp;

  static Future<void> ensureDatabase({required String language}) async {
    final path = await databasePath();
    final pending = await SyncMigrationSafety.upgradePending(path);
    final state = StartupState();
    var shown = false;
    if (pending) {
      runner(StartupMigrationApp(state: state, language: language, upgrading: pending));
      shown = true;
    }
    while (true) {
      final sw = Stopwatch()..start();
      try {
        await openDatabase();
        if (pending) {
          await DiagEvents.record('db_upgrade_done', numbers: {'ms': sw.elapsedMilliseconds});
        }
        SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.done);
        state.set(StartupPhase.done);
        return;
      } catch (e) {
        await DiagEvents.record('db_open_failed', numbers: {'ms': sw.elapsedMilliseconds});
        await DiagEvents.record('db_error_${DiagEvents.safeCode(e.runtimeType.toString().toLowerCase())}');
        SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.failed);
        if (!shown) {
          runner(StartupMigrationApp(state: state, language: language, upgrading: pending));
          shown = true;
        }
        state.set(StartupPhase.failed);
        await state.retryRequested();
        state.set(StartupPhase.running);
        SyncMigrationSafety.progress.value = const UpgradeProgress(UpgradeStage.upgrading);
      }
    }
  }
}

enum StartupPhase { running, failed, done }

class StartupState extends ChangeNotifier {
  StartupPhase phase = StartupPhase.running;
  Completer<void>? _retry;

  void set(StartupPhase p) {
    phase = p;
    if (p == StartupPhase.failed) _retry = Completer<void>();
    notifyListeners();
  }

  Future<void> retryRequested() => (_retry ??= Completer<void>()).future;

  void retry() {
    final r = _retry;
    if (r != null && !r.isCompleted) r.complete();
  }
}

class StartupMigrationApp extends StatelessWidget {
  const StartupMigrationApp({super.key, required this.state, required this.language, this.upgrading = true});
  final StartupState state;
  final String language;

  /// An upgrade was pending: the failure note may say nothing changed (one
  /// transaction). Otherwise it is a plain "could not open" message.
  final bool upgrading;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations(language);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: Locale(language),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: ListenableBuilder(
        listenable: state,
        builder: (context, _) => state.phase == StartupPhase.failed
            ? UpgradeFailedScreen(l: l, onRetry: state.retry, upgrading: upgrading)
            : UpgradeProgressScreen(l: l),
      ),
    );
  }
}

/// "جاري تحديث بياناتك… لا تغلق التطبيق" with live progress.
class UpgradeProgressScreen extends StatefulWidget {
  const UpgradeProgressScreen({super.key, required this.l});
  final AppLocalizations l;

  @override
  State<UpgradeProgressScreen> createState() => _UpgradeProgressScreenState();
}

class _UpgradeProgressScreenState extends State<UpgradeProgressScreen> {
  int _seconds = 0;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: ValueListenableBuilder<UpgradeProgress>(
                valueListenable: SyncMigrationSafety.progress,
                builder: (context, pr, _) {
                  final copying = pr.stage == UpgradeStage.copying;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.system_update_alt, size: 56),
                      const SizedBox(height: 20),
                      Text(
                        l.upgradeTitle,
                        key: const ValueKey('upgrade_title'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(l.upgradeNote, textAlign: TextAlign.center),
                      const SizedBox(height: 24),
                      LinearProgressIndicator(
                        key: const ValueKey('upgrade_progress'),
                        value: copying ? pr.fraction : null,
                        minHeight: 8,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        copying
                            ? l.upgradeCopying(((pr.fraction ?? 0) * 100).round())
                            : l.upgradeWorking(_seconds),
                        key: const ValueKey('upgrade_stage'),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The upgrade failed; nothing was changed. Retry or share a redacted
/// report (no names, amounts, keys or full ids; SyncDiagnostics).
class UpgradeFailedScreen extends StatelessWidget {
  const UpgradeFailedScreen({super.key, required this.l, required this.onRetry, this.upgrading = true});
  final AppLocalizations l;
  final VoidCallback onRetry;
  final bool upgrading;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(28),
          children: [
            const Icon(Icons.error_outline, size: 56),
            const SizedBox(height: 16),
            Text(
              l.upgradeFailedTitle,
              key: const ValueKey('upgrade_failed'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 12),
            Text(upgrading ? l.upgradeFailedNote : l.upgradeOpenFailedNote, textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton.icon(
              key: const ValueKey('upgrade_retry'),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(l.retry),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('upgrade_share'),
              onPressed: () async {
                try {
                  final report = await SyncDiagnostics.startupReport();
                  await SharePlus.instance.share(ShareParams(text: report, subject: l.upgradeShareReport));
                } on Object {
                  if (context.mounted) AppSnackBar.show(context, l.shareFailed, severity: AppSnackBarSeverity.error);
                }
              },
              icon: const Icon(Icons.share),
              label: Text(l.upgradeShareReport),
            ),
          ],
        ),
      ),
    );
  }
}
