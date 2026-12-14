// spec 047: "Send feedback" tickets — what the sender posts and how each
// answer is shown.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/tickets/ticket_sender.dart';

typedef Call = ({Uri url, Map<String, Object?> body, Map<String, String> h});

void main() {
  late List<Call> calls;
  late int status;
  late Object? reply;

  TicketSender wire({String? token, String? version = '2.0.2'}) => TicketSender(
    baseUrl: Uri.parse('https://abc.supabase.co'),
    publishableKey: 'pk_public',
    accessToken: () async => token,
    appVersion: version,
    os: 'windows 11',
    http: (url, body, headers) async {
      calls.add((url: url, body: body, h: headers));
      return (status: status, body: reply);
    },
  );

  setUp(() {
    calls = [];
    status = 201;
    reply = {'ok': true, 'id': 42};
  });

  test('AC-047-8 posts the ticket fields with source app and the session; '
      'never an email from the app', () async {
    final r = await wire(token: 'jwt-1').send(
      kind: TicketKind.idea,
      title: '  Dark mode for logs  ',
      body: 'The log view is too bright at night.',
    );
    expect(r, isA<TicketSent>().having((s) => s.id, 'id', 42));
    expect(
      calls.single.url.toString(),
      'https://abc.supabase.co/functions/v1/ticket',
    );
    expect(calls.single.body, {
      'kind': 'idea',
      'source': 'app',
      'title': 'Dark mode for logs',
      'body': 'The log view is too bright at night.',
      'app': {'version': '2.0.2', 'os': 'windows 11'},
    });
    expect(calls.single.h['apikey'], 'pk_public');
    expect(calls.single.h['authorization'], 'Bearer jwt-1');

    await wire(version: null).send(
      kind: TicketKind.note,
      title: 'Thanks',
      body: 'Nothing broken, just thanks.',
    );
    expect(calls.last.h.containsKey('authorization'), isFalse);
    expect(calls.last.body['app'], {'os': 'windows 11'});
  });

  test('AC-047-8 long text is cut to the server limits', () async {
    await wire().send(
      kind: TicketKind.problem,
      title: 'T' * 400,
      body: 'b' * 9000,
    );
    expect(
      (calls.single.body['title']! as String).length,
      TicketSender.maxTitle,
    );
    expect((calls.single.body['body']! as String).length, TicketSender.maxBody);
  });

  test('AC-047-8 a refusal shows the server reason; busy, errors and offline '
      'have their own lines', () async {
    status = 400;
    reply = {
      'ok': false,
      'reason': 'Write a short title (3 characters or more).',
    };
    expect(
      await wire().send(kind: TicketKind.problem, title: 'ab', body: 'x' * 20),
      isA<TicketNotSent>().having(
        (r) => r.reason,
        'reason',
        contains('short title'),
      ),
    );
    status = 429;
    reply = {'ok': false};
    expect(
      await wire().send(kind: TicketKind.problem, title: 'abc', body: 'x' * 20),
      isA<TicketNotSent>().having(
        (r) => r.reason,
        'reason',
        contains('Too many'),
      ),
    );
    status = 500;
    expect(
      await wire().send(kind: TicketKind.problem, title: 'abc', body: 'x' * 20),
      isA<TicketNotSent>().having(
        (r) => r.reason,
        'reason',
        contains('could not be sent'),
      ),
    );
    final offline = TicketSender(
      baseUrl: Uri.parse('https://abc.supabase.co'),
      publishableKey: 'pk',
      http: (_, _, _) async => throw const SocketException('offline'),
    );
    expect(
      await offline.send(kind: TicketKind.idea, title: 'abc', body: 'x' * 20),
      isA<TicketNotSent>().having(
        (r) => r.reason,
        'reason',
        contains('No connection'),
      ),
    );
  });

  test(
    'a token that cannot be read sends the ticket without a session',
    () async {
      final sender = TicketSender(
        baseUrl: Uri.parse('https://abc.supabase.co'),
        publishableKey: 'pk',
        accessToken: () async => throw StateError('keychain locked'),
        http: (url, body, headers) async {
          calls.add((url: url, body: body, h: headers));
          return (status: 201, body: {'ok': true, 'id': '7'});
        },
      );
      final r = await sender.send(
        kind: TicketKind.idea,
        title: 'abc',
        body: 'x' * 20,
      );
      expect(r, isA<TicketSent>().having((s) => s.id, 'id', 7));
      expect(calls.single.h.containsKey('authorization'), isFalse);
    },
  );
}
