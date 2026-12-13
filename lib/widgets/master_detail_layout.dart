import 'package:flutter/material.dart';

import 'responsive.dart';

/// UX-1 D-02: list on the start side, the selected item's detail beside it,
/// when the available width allows. Below [Breakpoints.masterDetail] only
/// [master] is shown and the caller pushes the detail as a route (phones and
/// portrait small tablets keep their current behaviour).
class MasterDetailLayout extends StatelessWidget {
  final Widget Function(BuildContext context, bool twoPane) masterBuilder;

  /// Detail of the selected item; null shows [placeholder].
  final Widget? detail;
  final Widget placeholder;

  const MasterDetailLayout({
    super.key,
    required this.masterBuilder,
    required this.detail,
    required this.placeholder,
  });

  static const double listWidth = 380;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoPane = constraints.maxWidth >= Breakpoints.masterDetail;
        if (!twoPane) return masterBuilder(context, false);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: listWidth, child: masterBuilder(context, true)),
            const VerticalDivider(width: 1),
            Expanded(
              child: KeyedSubtree(
                key: const ValueKey('master_detail_pane'),
                child: detail ?? placeholder,
              ),
            ),
          ],
        );
      },
    );
  }
}
