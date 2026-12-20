import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elmahdi_cloud/elmahdi_cloud.dart';
import 'package:elmahdi_cloud/elmahdi_cloud_feedback.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/app_notification.dart';
import '../license_service.dart';
import 'cloud_clients.dart';

/// What a replies lookup achieved. Never carries an error message: the caller
/// shows nothing for any of these.
enum FeedbackRepliesStatus {
  /// Nothing to ask: this installation never sent feedback.
  skipped,

  /// The server answered; [FeedbackRepliesResult.replies] holds every reply.
  ok,

  /// No connection, timeout or a server outage. The cached replies stay.
  offline,

  /// The server does not offer the route (404 or similar). Silently ignored.
  unsupported,

  /// Any other refusal. Silently ignored.
  failed,
}

class FeedbackRepliesResult {
  final FeedbackRepliesStatus status;
  final List<AppNotification> replies;
  const FeedbackRepliesResult(this.status, [this.replies = const []]);
}

/// Support replies to the user's own feedback, read through the Cloud SDK
/// (`CloudFeedback.mine`). The request carries the same public key and
/// installation key as the send, and no new data: the server finds the tickets
/// by the installation key it already stored.
///
/// Replies become ordinary inbox rows (see [AppNotification.isFeedbackReply]);
/// [AppOpsService] writes them to the inbox store.
class FeedbackReplies {
  FeedbackReplies._();

  static const String _kTickets = 'feedback_ticket_ids';
  static const String _kOriginals = 'feedback_originals';
  static const int maxTickets = 20;
  static const int maxOriginalChars = 300;
  static const int _maxReplyIndex = 255;

  static final RegExp _ticketId = RegExp(r'^[a-f0-9]{32}$');

  /// Stable inbox id of reply [n] of [ticketId]. Negative and far below every
  /// other id family (see [AppNotification.feedbackReplyBase]).
  static int replyId(String ticketId, int n) {
    final prefix = int.parse(ticketId.substring(0, 8), radix: 16);
    final index = n < 0 ? 0 : (n > _maxReplyIndex ? _maxReplyIndex : n);
    return AppNotification.feedbackReplyBase - (prefix * 256 + index);
  }

  /// Remembers that this installation sent [ticketId], so the lookup is made
  /// at all. Best effort: a storage failure never fails a send.
  static Future<void> remember(String ticketId) async {
    if (!_ticketId.hasMatch(ticketId)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = (prefs.getStringList(_kTickets) ?? <String>[]).toList();
      ids.remove(ticketId);
      ids.add(ticketId);
      final kept = ids.length > maxTickets ? ids.sublist(ids.length - maxTickets) : ids;
      await prefs.setStringList(_kTickets, kept);
    } catch (_) {}
  }

  static Future<List<String>> knownTickets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_kTickets) ?? const <String>[]).where(_ticketId.hasMatch).toList();
    } catch (_) {
      return const [];
    }
  }

  /// The user's original text for a reply, cut to [maxOriginalChars].
  static Future<String?> originalText(String? ticketId) async {
    if (ticketId == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kOriginals);
      if (raw == null) return null;
      final map = jsonDecode(raw);
      final v = map is Map ? map[ticketId] : null;
      return v is String && v.isNotEmpty ? v : null;
    } catch (_) {
      return null;
    }
  }

  static String truncate(String text) {
    final t = text.trim();
    final runes = t.runes.toList();
    if (runes.length <= maxOriginalChars) return t;
    return '${String.fromCharCodes(runes.take(maxOriginalChars)).trimRight()}\u2026';
  }

  /// Pure: turns tickets into inbox rows, one per reply. Unread state is kept
  /// by the store on upsert (an already read row stays read).
  static List<AppNotification> toNotifications(List<FeedbackTicket> tickets, DateTime now) {
    final out = <AppNotification>[];
    for (final t in tickets) {
      if (!_ticketId.hasMatch(t.id)) continue;
      for (final r in t.replies) {
        if (r.body.trim().isEmpty) continue;
        out.add(
          AppNotification(
            serverId: replyId(t.id, r.n),
            title: '',
            body: r.body,
            targetAudience: '${AppNotification.feedbackTicketPrefix}${t.id}',
            publishedAt: r.created,
            syncedAt: now,
          ),
        );
      }
    }
    return out;
  }

  /// Asks the server for this installation's tickets and replies. Never
  /// throws. Does nothing (and makes no request) until a feedback was sent.
  static Future<FeedbackRepliesResult> fetch({
    DateTime? now,
    @visibleForTesting String? installationKey,
  }) async {
    if (!CloudClients.isConfigured) return const FeedbackRepliesResult(FeedbackRepliesStatus.skipped);
    if ((await knownTickets()).isEmpty) {
      return const FeedbackRepliesResult(FeedbackRepliesStatus.skipped);
    }
    CloudFeedback? client;
    try {
      final installation = installationKey ?? await LicenseService.instance.readInstallationKey();
      if (installation == null) return const FeedbackRepliesResult(FeedbackRepliesStatus.skipped);
      client = CloudClients.feedback(installationKey: installation);
      if (client == null) return const FeedbackRepliesResult(FeedbackRepliesStatus.skipped);
      final tickets = await client.mine();
      await _saveOriginals(tickets);
      return FeedbackRepliesResult(
        FeedbackRepliesStatus.ok,
        toNotifications(tickets, now ?? DateTime.now()),
      );
    } on CloudError catch (e) {
      if (e.status == 404 || e.status == 405 || e.status == 501) {
        return const FeedbackRepliesResult(FeedbackRepliesStatus.unsupported);
      }
      if (e.retryable || e.status == 0) return const FeedbackRepliesResult(FeedbackRepliesStatus.offline);
      return const FeedbackRepliesResult(FeedbackRepliesStatus.failed);
    } on SocketException {
      return const FeedbackRepliesResult(FeedbackRepliesStatus.offline);
    } on TimeoutException {
      return const FeedbackRepliesResult(FeedbackRepliesStatus.offline);
    } catch (_) {
      return const FeedbackRepliesResult(FeedbackRepliesStatus.failed);
    } finally {
      client?.close();
    }
  }

  static Future<void> _saveOriginals(List<FeedbackTicket> tickets) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = <String, String>{
        for (final t in tickets)
          if (t.replies.isNotEmpty && _ticketId.hasMatch(t.id)) t.id: truncate(t.message),
      };
      await prefs.setString(_kOriginals, jsonEncode(map));
    } catch (_) {}
  }
}
