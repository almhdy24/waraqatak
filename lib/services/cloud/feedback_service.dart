import 'dart:async';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:elmahdi_cloud/elmahdi_cloud_feedback.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../core/constants/app_constants.dart';
import '../license_service.dart';
import 'cloud_clients.dart';
import 'feedback_replies.dart';

/// What the person is reporting (mapped to the SDK's kinds here, so screens never import the SDK).
enum FeedbackCategory { bug, idea, question, other }

/// What happened to a feedback report, in terms the screen can word.
enum FeedbackOutcome { sent, duplicate, notConfigured, offline, tooMany, rejected, unavailable }

class FeedbackResult {
  final FeedbackOutcome outcome;
  final String? ticketId;
  final String? code;
  const FeedbackResult(this.outcome, {this.ticketId, this.code});
  bool get ok => outcome == FeedbackOutcome.sent || outcome == FeedbackOutcome.duplicate;
}

/// Sends a bug report, idea or question to the owner through Elmahdi Cloud.
///
/// Privacy: the report holds the text the person typed, its type, the app
/// version, the platform name and the language. The request also carries the
/// installation key (a random per-install value the server stores only as a
/// hash) so the reply can be delivered to this device. No contact address,
/// account or business data is sent.
class FeedbackService {
  FeedbackService._();

  static Future<FeedbackResult> send({
    required FeedbackCategory kind,
    required String message,
    String locale = 'ar',
    @visibleForTesting String? installationKey,
  }) async {
    final installation = installationKey ?? await LicenseService.instance.getOrCreateInstallationKey();
    if (installation == null) return const FeedbackResult(FeedbackOutcome.unavailable);
    final feedback = _client(installation);
    if (feedback == null) return const FeedbackResult(FeedbackOutcome.notConfigured);
    try {
      final receipt = await feedback.send(
        kind: FeedbackKind.values.firstWhere((k) => k.name == kind.name),
        message: message.trim(),
        appVersion: AppConstants.appVersion,
        platform: _platform,
        locale: locale,
      );
      // Remember the ticket so replies can be looked up later.
      await FeedbackReplies.remember(receipt.id);
      return FeedbackResult(
        receipt.duplicate ? FeedbackOutcome.duplicate : FeedbackOutcome.sent,
        ticketId: receipt.id,
      );
    } on CloudError catch (e) {
      if (e.status == 429) return FeedbackResult(FeedbackOutcome.tooMany, code: e.code);
      if (e.retryable) return FeedbackResult(FeedbackOutcome.unavailable, code: e.code);
      return FeedbackResult(FeedbackOutcome.rejected, code: e.code);
    } on SocketException {
      return const FeedbackResult(FeedbackOutcome.offline);
    } on TimeoutException {
      return const FeedbackResult(FeedbackOutcome.offline);
    } on ArgumentError {
      return const FeedbackResult(FeedbackOutcome.rejected, code: 'invalid_feedback');
    } catch (_) {
      return const FeedbackResult(FeedbackOutcome.unavailable);
    } finally {
      feedback.close();
    }
  }

  static CloudFeedback? _client(String installation) =>
      CloudClients.feedback(installationKey: installation);

  static String get _platform {
    try {
      return Platform.operatingSystem;
    } catch (_) {
      return 'android';
    }
  }
}
