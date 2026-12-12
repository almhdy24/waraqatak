// S3-15: accounting tools hub shows only the tools the user may open.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warqatek/database/access_dao.dart';
import 'package:warqatek/localization/app_localizations.dart';
import 'package:warqatek/models/app_user.dart';
import 'package:warqatek/screens/accounting_tools_screen.dart';
import 'package:warqatek/services/access/permission_registry.dart';
import 'package:warqatek/services/access/session_manager.dart';

void main() {
  setUpAll(() => SessionManager.enableInactivityTimer = false);
  tearDown(() => SessionManager.instance.resetForTesting());

  Widget app() => LanguageProvider(
    langCode: 'en',
    onChangeLanguage: (_) async {},
    child: const MaterialApp(
      locale: Locale('en'),
      localizationsDelegates: [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: [Locale('ar'), Locale('en')],
      home: AccountingToolsScreen(),
    ),
  );

  void session(Set<String> permissions) =>
      SessionManager.instance.setSessionForTesting(
        AppUser(
          id: 'u',
          workspaceId: AccessDao.defaultWorkspaceId,
          username: 'u',
          displayName: 'u',
          roleId: 'r',
          isOwner: false,
          isActive: true,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
        permissions: permissions,
      );

  testWidgets('owner (single user) sees every group', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final l10n = AppLocalizations('en');
    for (final t in [
      l10n.toolsGroupSetup,
      l10n.toolsGroupDaily,
      l10n.toolsGroupPeriodEnd,
      l10n.openingBalancesTitle,
      l10n.yearEndClosingTitle,
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
  });

  testWidgets('report-only user sees reports and budgets, not posting tools', (
    tester,
  ) async {
    session({PermissionRegistry.reportsViewFinancials});
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final l10n = AppLocalizations('en');
    expect(find.text(l10n.vatReturnTitle), findsOneWidget);
    expect(find.text(l10n.budgetsTitle), findsOneWidget);
    expect(find.text(l10n.manualJournal), findsNothing);
    expect(find.text(l10n.openingBalancesTitle), findsNothing);
    expect(find.text(l10n.toolsGroupSetup), findsNothing);
  });
}
