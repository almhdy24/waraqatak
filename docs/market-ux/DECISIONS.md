# Decisions

- App base 831b7fa3bb0194fc457ed8c04759e663409efb85 is the current release version on origin/main, includes release/merge-all plus CI repair. Website main 8bb65816d5daf17d11514888acd49577a19fd24f has no help tree. Source the committed guide only from ae58a63, exclude unrelated working edits. No publishing.
- User instructions supersede the older style guide on repetitive question headings. Keep fixed example data. Reuse the existing approved Settings URL.
- Remote CI is the verification gate for these branches per session instructions. No Flutter or SQLite locally. No financial or permission changes.

Retain the established terminology in docs/GLOSSARY_AR.md and test/localization/localization_lint_test.dart, including إيصال دفع and سند مصروف. Use مخزن as in Stage 4. Keep language picker names in their native language. Browser handoff cannot confirm a page loaded and no network probe runs.

The optional tour appears only before a business exists. Existing users keep Settings help. App localization audit covers the main file and three parts, plus a literal scan of screens and widgets. Use explicit Western locale in the changed money/date views and leave accounting precision intact. Preserve the original controlled setup fields and currency confirmation.

Full lib scan includes model and service literals. Leave digit conversion tables and the subscription message asserted in test/screens/subscription_landing_screen_test.dart intact. Preserve diagnostic IDs used by tests. Existing activation support buttons in activation_key_input_widget.dart at the base are outside this task. No links added to protected screens.

Logo cleanup is limited to generated logo files in the app documents directory. Preserve other paths even after a successful edit.

Keep the sales report available to sales staff. Omit the drawer comparison when financial data is unavailable, since the correct expected cash could reveal restricted outflows.
