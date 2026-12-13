import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../utils/date_format_utils.dart';
import 'app_date_picker.dart';

/// UX-1 I-02: document date on create (default today), with one-tap
/// «اليوم» / «أمس» and a picker for older dates. A period-lock refusal
/// still comes from the service on save.
class DocumentDateField extends StatelessWidget {
  const DocumentDateField({
    super.key,
    required this.date,
    required this.onChanged,
  });

  /// The chosen day (time of day is ignored here).
  final DateTime date;
  final ValueChanged<DateTime> onChanged;

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// The timestamp to save: now when [day] is today, else that day at the
  /// current time of day (keeps same-day ordering natural).
  static DateTime timestampFor(DateTime day, {DateTime? now}) {
    final n = now ?? DateTime.now();
    if (_day(day) == _day(n)) return n;
    return DateTime(day.year, day.month, day.day, n.hour, n.minute, n.second);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final today = _day(DateTime.now());
    final yesterday = today.subtract(const Duration(days: 1));
    final selected = _day(date);
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              key: const ValueKey('document_date_tile'),
              leading: const Icon(Icons.calendar_today_outlined),
              title: Text(l10n.date),
              subtitle: Text(AppDateUtils.formatDate(selected)),
              trailing: const Icon(Icons.edit_calendar_outlined),
              onTap: () async {
                final picked = await AppDatePicker.show(
                  context: context,
                  initialDate: selected,
                  firstDate: DateTime(2020),
                  lastDate: today,
                );
                if (picked != null) onChanged(_day(picked));
              },
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(l10n.today),
                    selected: selected == today,
                    onSelected: (_) => onChanged(today),
                  ),
                  ChoiceChip(
                    label: Text(l10n.yesterday),
                    selected: selected == yesterday,
                    onSelected: (_) => onChanged(yesterday),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
