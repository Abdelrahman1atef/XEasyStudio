// Error reports (owner request 2026-11-11): the "Send a report?" window over
// the running app, and the Settings choice.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/reports/error_report.dart';
import 'package:xeasy_studio/src/reports/error_reporter.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../reports/error_report_test.dart' show finishedJob;
import '../reports/error_reporter_test.dart' show FakeSender;
import 'app_test.dart';

StackTrace _stack(String where) =>
    StackTrace.fromString('#0      $where (package:xeasy_studio/x.dart:1:1)');

void main() {
  late FakeSender sender;
  late ErrorReporter reporter;

  Future<Studio> pump(WidgetTester tester) => pumpStudio(
    tester,
    reports: (settings) =>
        reporter = ErrorReporter(settings: settings, sender: sender),
  );

  setUp(() => sender = FakeSender());

  testWidgets('an app error asks first; Send goes with the note and '
      '"Always send" sticks', (tester) async {
    final studio = await pump(tester);
    expect(find.text('Send report'), findsNothing);

    reporter.reportError(
      StateError('the list was empty'),
      _stack('Shell.build'),
      source: 'flutter',
    );
    await settle(tester);
    expect(find.text('XEasyStudio ran into a problem'), findsOneWidget);
    expect(find.text('Bad state: the list was empty'), findsOneWidget);
    expect(sender.sent, isEmpty, reason: 'nothing goes before the answer');

    // "Show what is sent" shows exactly the report.
    await tester.tap(find.text('Show what is sent'));
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('report-preview')), findsOneWidget);
    expect(
      find.textContaining('"signature": "${reporter.pending!.signature}"'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('report-note')),
      'I opened Settings',
    );
    await tester.tap(find.byKey(const ValueKey('report-always')));
    await tester.tap(find.text('Send report'));
    await settle(tester);
    expect(find.text('Send report'), findsNothing);
    expect(sender.sent.single.note, 'I opened Settings');
    expect(sender.sent.single.kind, ReportKind.crash);
    expect(find.text('Report sent. Thank you.'), findsOneWidget);
    expect(studio.services.settings.reportMode, ReportMode.always);
  });

  testWidgets('Don\'t send sends nothing; the same problem is not asked '
      'again', (tester) async {
    await pump(tester);
    reporter.reportError(StateError('x'), _stack('A.b'), source: 'platform');
    await settle(tester);
    await tester.tap(find.text("Don't send"));
    await settle(tester);
    expect(find.text('Send report'), findsNothing);
    reporter.reportError(StateError('x'), _stack('A.b'), source: 'platform');
    await settle(tester);
    expect(find.text('Send report'), findsNothing);
    expect(sender.sent, isEmpty);
  });

  testWidgets('a failed build asks with its own words', (tester) async {
    await pump(tester);
    final job = await tester.runAsync(
      () => finishedJob(XcrossCommands.build(mode: BuildMode.release), [
        'error: [build.pods_failed] CocoaPods could not find a spec',
      ]),
    );
    reporter.jobFinished(job!);
    await settle(tester);
    expect(find.text('The build failed'), findsOneWidget);
    expect(find.text('Build & Run failed'), findsOneWidget);
    await tester.tap(find.text('Send report'));
    await settle(tester);
    expect(sender.sent.single.kind, ReportKind.build);
    expect(sender.sent.single.message, contains('CocoaPods'));
  });

  testWidgets('Settings: Ask each time, Always send, Never send', (
    tester,
  ) async {
    final studio = await pump(tester);
    await go(tester, 'Settings');
    final card = find.byKey(const ValueKey('settings-error-reports'));
    await tester.scrollUntilVisible(
      card,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester, 2);
    expect(find.text('Ask each time'), findsOneWidget);
    await tester.tap(find.text('Never send'));
    await settle(tester, 2);
    expect(studio.services.settings.reportMode, ReportMode.never);
    reporter.reportError(StateError('y'), _stack('B.c'), source: 'flutter');
    await settle(tester);
    expect(find.text('Send report'), findsNothing);
    expect(sender.sent, isEmpty);
  });
}
