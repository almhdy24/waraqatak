import 'dart:convert';

import 'package:elmahdi_cloud/elmahdi_cloud_feedback.dart' show FeedbackKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:warqatek/services/cloud/cloud_clients.dart';
import 'package:warqatek/services/cloud/feedback_service.dart';

void main() {
  final installation = 'a' * 64;
  final publicKey = 'ecp_${'c' * 64}';
  late List<http.Request> requests;

  void serve(http.Response Function(http.Request) handler) {
    CloudClients.debugUse(
      publicKey: publicKey,
      client: MockClient((request) async {
        requests.add(request);
        return handler(request);
      }),
    );
  }

  http.Response json(int status, Map<String, Object?> body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  setUp(() => requests = []);
  tearDown(() => CloudClients.debugReset());

  test('a report is sent with only the typed text, version, platform and language', () async {
    serve((r) => json(200, {'ok': true, 'id': 't1', 'kind': 'bug', 'status': 'new', 'attachments': 0}));
    final result = await FeedbackService.send(
      kind: FeedbackKind.bug,
      message: '  The report does not print  ',
      contact: ' me@example.com ',
      locale: 'en',
      installationKey: installation,
    );
    expect(result.outcome, FeedbackOutcome.sent);
    expect(result.ticketId, 't1');
    expect(requests, hasLength(1));
    expect(requests.single.url.path, endsWith('/feedback/send'));
    final body = requests.single.body;
    expect(body, contains('The report does not print'));
    expect(body, contains('me@example.com'));
    expect(body, isNot(contains(installation)));
  });

  test('a repeated report is reported as a duplicate, not an error', () async {
    serve((r) => json(200, {'ok': true, 'id': 't1', 'kind': 'bug', 'status': 'new', 'duplicate': true}));
    final result = await FeedbackService.send(kind: FeedbackKind.idea, message: 'x', installationKey: installation);
    expect(result.outcome, FeedbackOutcome.duplicate);
    expect(result.ok, isTrue);
  });

  test('limits, outages and refusals map to their own outcomes', () async {
    serve((r) => json(429, {'ok': false, 'code': 'feedback_limit'}));
    expect((await FeedbackService.send(kind: FeedbackKind.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.tooMany);
    serve((r) => json(503, {'ok': false, 'code': 'unavailable'}));
    expect((await FeedbackService.send(kind: FeedbackKind.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.unavailable);
    serve((r) => json(422, {'ok': false, 'code': 'invalid_feedback'}));
    expect((await FeedbackService.send(kind: FeedbackKind.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.rejected);
  });

  test('without a cloud key nothing is sent', () async {
    CloudClients.debugUse(publicKey: null);
    final result = await FeedbackService.send(kind: FeedbackKind.bug, message: 'x', installationKey: installation);
    expect(result.outcome, FeedbackOutcome.notConfigured);
    expect(requests, isEmpty);
  });
}
