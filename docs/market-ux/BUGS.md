# Findings outside this UI change

## Fixed on this branch — leaving setup could delete the saved logo

Static evidence at 831b7fa, lib/screens/business_setup_screen.dart. _load assigns business.logoPath to _logoPath. _pickLogo deletes the prior file after writing the replacement. _removeLogo deletes the file synchronously. Both happen before _save updates the business record. Back or a failed save can leave the stored path pointing to a missing file. No user files were touched or deletion attempted. Reproduce only on a disposable test profile. The form now stages the replacement and clears the stored path explicitly on confirmed removal. Only a successful database write permits cleanup of the old app-managed file. Regression coverage is in test/services/business_logo_draft_test.dart.

## Fixed in this branch

A failed _load used to dismiss the spinner and leave the default setup form editable even if an existing business could not be read. The catch now offers Retry and Back. No write occurs from that state.

## Fixed on this branch — daily closing could show a false shortage for a salesperson

Static evidence at 831b7fa in lib/services/access/access_seeder.dart:15–33 and screen_access_policy.dart:285–287. The salesperson template grants reportsViewSales and lacks reportsViewFinancials. Sales access opens DailyClosingReportScreen. In lib/screens/reports/daily_closing_report_screen.dart:439–441,539–547 the latter permission controls whether cash out is read or treated as zero. Lines 606–607,699–714 and 757–782 still display expected cash and variance. PDF, text and CSV have corresponding calculations at 135,279,333.

Example to reproduce on disposable data only. With opening 100, cash in 50, cash out 20 and actual 130, financial access sees expected 130. A sales-only account can see 150 and a shortage of 20. Compare both accounts on the same date. Not reproduced on hardware. Daily closing now omits reconciliation from the screen, PDF, shared text and CSV when outflows are unavailable. The existing sales report and separate shift data remain accessible as before. Permissions and accounting are unchanged. See test/services/daily_closing_report_test.dart.
