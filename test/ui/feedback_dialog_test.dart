// spec 047: "Send feedback" — the top-bar button, the window, and what is sent.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/tickets/ticket_sender.dart';

import 'app_test.dart';

void main() {
  late List<Map<String, Object?>> sent;
  late ({int status, Object? body}) answer;

  TicketSender sender() => TicketSender(
    baseUrl: Uri.parse('https://abc.supabase.co'),
    publishableKey: 'pk',
    appVersion: '2.0.2',
    http: (url, body, headers) async {
      sent.add(body);
      return answer;
    },
  );

  setUp(() {
    sent = [];
    answer = (status: 201, body: {'ok': true, 'id': 12});
  });

  testWidgets('AC-047-9 without the service (developer builds) there is no '
      'feedback button', (tester) async {
    await pumpStudio(tester);
    expect(find.byKey(const ValueKey('send-feedback')), findsNothing);
  });

  testWidgets('AC-047-9 the top-bar button opens the window; short text is '
      'refused on the spot; a sent ticket shows its number', (tester) async {
    await pumpStudio(tester, tickets: sender());
    await tester.tap(find.byKey(const ValueKey('send-feedback')));
    await settle(tester);
    expect(find.text('Send feedback'), findsOneWidget);
    expect(find.text('Report a problem'), findsOneWidget);

    await tester.tap(find.text('Send ticket'));
    await settle(tester);
    expect(
      find.text('Write a short title (3 characters or more).'),
      findsOneWidget,
    );
    expect(
      find.text('Write the details (10 characters or more).'),
      findsOneWidget,
    );
    expect(sent, isEmpty, reason: 'nothing goes before the text is valid');

    await tester.tap(find.byKey(const ValueKey('feedback-kind-idea')));
    await tester.enterText(
      find.byKey(const ValueKey('feedback-title')),
      'Dark mode for logs',
    );
    await tester.enterText(
      find.byKey(const ValueKey('feedback-body')),
      'The log view is too bright at night.',
    );
    await tester.tap(find.text('Send ticket'));
    await settle(tester);

    expect(sent.single['kind'], 'idea');
    expect(sent.single['source'], 'app');
    expect(sent.single['title'], 'Dark mode for logs');
    expect(find.text('Thank you. Ticket #12 was sent.'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(find.byKey(const ValueKey('feedback-sent')), findsNothing);
  });

  testWidgets('AC-047-9 a failed send keeps the text and says why', (
    tester,
  ) async {
    answer = (status: 429, body: {'ok': false});
    await pumpStudio(tester, tickets: sender());
    await tester.tap(find.byKey(const ValueKey('send-feedback')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('feedback-title')),
      'Device list empty',
    );
    await tester.enterText(
      find.byKey(const ValueKey('feedback-body')),
      'My iPhone is plugged in but nothing shows.',
    );
    await tester.tap(find.text('Send ticket'));
    await settle(tester);
    expect(find.byKey(const ValueKey('feedback-error')), findsOneWidget);
    expect(find.textContaining('Too many tickets'), findsOneWidget);
    expect(
      find.text('Device list empty'),
      findsOneWidget,
      reason: 'the text is kept to try again',
    );
    expect(
      sent.single['kind'],
      'problem',
      reason: 'Report a problem is the default',
    );
  });
}
