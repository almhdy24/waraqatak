import 'dart:convert';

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

  test('a report carries the text, type, version, platform and language and no contact field', () async {
    serve((r) => json(200, {'ok': true, 'id': 't1', 'kind': 'bug', 'status': 'new', 'attachments': 0}));
    final result = await FeedbackService.send(
      kind: FeedbackCategory.bug,
      message: '  The report does not print  ',
      locale: 'en',
      installationKey: installation,
    );
    expect(result.outcome, FeedbackOutcome.sent);
    expect(result.ticketId, 't1');
    expect(requests, hasLength(1));
    expect(requests.single.url.path, endsWith('/feedback/send'));
    final fields = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(fields.keys.toSet(), {'kind', 'message', 'app_version', 'platform', 'locale'});
    expect(fields['kind'], 'bug');
    expect(fields['message'], 'The report does not print');
    expect(fields['locale'], 'en');
    expect(fields.containsKey('contact'), isFalse);
    expect(fields.containsKey('email'), isFalse);
    expect(requests.single.body, isNot(contains('@')));
    // The installation key travels only as a header, never in the body.
    expect(requests.single.body, isNot(contains(installation)));
    expect(requests.single.headers['X-Installation-Key'], installation);
  });

  test('a repeated report is reported as a duplicate, not an error', () async {
    serve((r) => json(200, {'ok': true, 'id': 't1', 'kind': 'bug', 'status': 'new', 'duplicate': true}));
    final result = await FeedbackService.send(kind: FeedbackCategory.idea, message: 'x', installationKey: installation);
    expect(result.outcome, FeedbackOutcome.duplicate);
    expect(result.ok, isTrue);
  });

  test('limits, outages and refusals map to their own outcomes', () async {
    serve((r) => json(429, {'ok': false, 'code': 'feedback_limit'}));
    expect((await FeedbackService.send(kind: FeedbackCategory.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.tooMany);
    serve((r) => json(503, {'ok': false, 'code': 'unavailable'}));
    expect((await FeedbackService.send(kind: FeedbackCategory.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.unavailable);
    serve((r) => json(422, {'ok': false, 'code': 'invalid_feedback'}));
    expect((await FeedbackService.send(kind: FeedbackCategory.bug, message: 'x', installationKey: installation)).outcome,
        FeedbackOutcome.rejected);
  });

  test('without a cloud key nothing is sent', () async {
    CloudClients.debugUse(publicKey: null);
    final result = await FeedbackService.send(kind: FeedbackCategory.bug, message: 'x', installationKey: installation);
    expect(result.outcome, FeedbackOutcome.notConfigured);
    expect(requests, isEmpty);
  });
}
