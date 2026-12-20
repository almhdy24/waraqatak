import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../localization/cloud_strings.dart';
import '../services/cloud/feedback_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/responsive.dart';

/// "Send feedback": a report, an idea or a question for the owner.
class FeedbackScreen extends StatefulWidget {
  /// Replaceable in tests.
  final Future<FeedbackResult> Function({
    required FeedbackCategory kind,
    required String message,
    String? contact,
    String locale,
  }) sender;

  const FeedbackScreen({super.key, this.sender = FeedbackService.send});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _message = TextEditingController();
  final _contact = TextEditingController();
  FeedbackCategory _kind = FeedbackCategory.bug;
  bool _busy = false;
  String? _error;

  static final _email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void dispose() {
    _message.dispose();
    _contact.dispose();
    super.dispose();
  }

  String _label(AppLocalizations l, FeedbackCategory k) => switch (k) {
        FeedbackCategory.bug => l.feedbackKindBug,
        FeedbackCategory.idea => l.feedbackKindIdea,
        FeedbackCategory.question => l.feedbackKindQuestion,
        FeedbackCategory.other => l.feedbackKindOther,
      };

  String _outcome(AppLocalizations l, FeedbackOutcome o) => switch (o) {
        FeedbackOutcome.sent => l.feedbackSent,
        FeedbackOutcome.duplicate => l.feedbackDuplicate,
        FeedbackOutcome.notConfigured => l.feedbackNotConfigured,
        FeedbackOutcome.offline => l.feedbackOffline,
        FeedbackOutcome.tooMany => l.feedbackTooMany,
        FeedbackOutcome.rejected => l.feedbackRejected,
        FeedbackOutcome.unavailable => l.feedbackUnavailable,
      };

  Future<void> _submit() async {
    final l = AppLocalizations.of(context);
    final text = _message.text.trim();
    final contact = _contact.text.trim();
    if (text.isEmpty) {
      setState(() => _error = l.feedbackEmptyMessage);
      return;
    }
    if (contact.isNotEmpty && !_email.hasMatch(contact)) {
      setState(() => _error = l.feedbackBadEmail);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.sender(
      kind: _kind,
      message: text,
      contact: contact.isEmpty ? null : contact,
      locale: l.langCode,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.ok) {
      AppSnackBar.show(context, _outcome(l, result.outcome));
      Navigator.of(context).pop(true);
    } else {
      setState(() => _error = _outcome(l, result.outcome));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.feedbackTitle)),
      body: ResponsiveCenter(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final k in FeedbackCategory.values)
                  ChoiceChip(
                    label: Text(_label(l, k)),
                    selected: _kind == k,
                    onSelected: _busy ? null : (_) => setState(() => _kind = k),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _message,
              enabled: !_busy,
              minLines: 5,
              maxLines: 10,
              maxLength: 1000,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                labelText: l.feedbackMessageLabel,
                hintText: l.feedbackMessageHint,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _contact,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: l.feedbackContactLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Text(l.feedbackPrivacyNote, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            Text(l.feedbackRepliesHint, style: Theme.of(context).textTheme.bodySmall),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error), semanticsLabel: _error),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: Text(_busy ? l.feedbackSending : l.feedbackSend),
            ),
          ],
        ),
      ),
    );
  }
}
