// Error reports (owner request 2026-11-11): asking, sending, "Always send",
// "Never send", once per problem, the offline outbox and the wire.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/reports/error_report.dart';
import 'package:xeasy_studio/src/reports/error_reporter.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

/// A sender that records what it was given and answers [result].
class FakeSender extends ReportSender {
  FakeSender([this.result = SendResult.sent])
    : super(baseUrl: Uri.parse('https://x.test'), publishableKey: 'pk');

  SendResult result;
  final List<ErrorReport> sent = [];

  @override
  Future<SendResult> send(ErrorReport report) async {
    sent.add(report);
    return result;
  }
}

StackTrace stack(String where) =>
    StackTrace.fromString('#0      $where (package:xeasy_studio/x.dart:1:1)');

void main() {
  late Settings settings;
  late FakeSender sender;
  late ErrorReporter reporter;

  setUp(() {
    settings = Settings();
    sender = FakeSender();
    reporter = ErrorReporter(settings: settings, sender: sender);
  });

  test('off without a sender: nothing is asked or sent', () {
    final off = ErrorReporter(settings: settings);
    off.reportError(StateError('x'), stack('a'), source: 'flutter');
    expect(off.enabled, isFalse);
    expect(off.pending, isNull);
  });

  test('ask (the default): the report waits for the user; the same problem '
      'is asked once per session', () async {
    expect(settings.reportMode, ReportMode.ask);
    var changes = 0;
    reporter.addListener(() => changes++);
    reporter.reportError(StateError('x'), stack('a'), source: 'flutter');
    reporter.reportError(StateError('x'), stack('a'), source: 'flutter');
    expect(reporter.pending, isNotNull);
    expect(changes, 1);
    expect(sender.sent, isEmpty, reason: 'nothing goes without a yes');

    final report = reporter.pending!;
    final result = await reporter.send(report, note: '  clicked Build  ');
    expect(result, SendResult.sent);
    expect(sender.sent.single.note, 'clicked Build');
    expect(reporter.pending, isNull);
    expect(settings.reportMode, ReportMode.ask);
  });

  test('Don\'t send drops it; "Always send" sends from then on, with a '
      'notice', () async {
    reporter.reportError(StateError('a'), stack('a'), source: 'flutter');
    reporter.dismiss(reporter.pending!);
    expect(reporter.pending, isNull);
    expect(sender.sent, isEmpty);

    reporter.reportError(StateError('b'), stack('b'), source: 'flutter');
    await reporter.send(reporter.pending!, always: true);
    expect(settings.reportMode, ReportMode.always);
    expect(sender.sent, hasLength(1));

    reporter.reportError(StateError('c'), stack('c'), source: 'platform');
    await pumpEventQueue();
    expect(reporter.pending, isNull, reason: 'not asked');
    expect(sender.sent, hasLength(2));
    expect(reporter.takeNotice(), 'The app hit a problem. A report was sent.');
    expect(reporter.takeNotice(), isNull);
  });

  test('never: nothing is asked or sent', () async {
    settings.reportMode = ReportMode.never;
    reporter.reportError(StateError('x'), stack('a'), source: 'flutter');
    await pumpEventQueue();
    expect(reporter.pending, isNull);
    expect(sender.sent, isEmpty);
  });

  test('at most three reports wait at once', () {
    for (var i = 0; i < 5; i++) {
      reporter.reportError(StateError('e$i'), stack('w$i'), source: 'flutter');
    }
    var n = 0;
    while (reporter.pending != null) {
      reporter.dismiss(reporter.pending!);
      n++;
    }
    expect(n, ErrorReporter.maxWaiting);
  });

  test('a failed build from the job list is offered with the project\'s '
      'native plugins and the engine version', () async {
    final dir = Directory.systemTemp.createTempSync('reporter_project');
    addTearDown(() => dir.deleteSync(recursive: true));
    File(p.join(dir.path, '.flutter-plugins-dependencies')).writeAsStringSync(
      jsonEncode({
        'plugins': {
          'ios': [
            {'name': 'firebase_core', 'path': '/c/firebase_core-3.1.0/'},
          ],
        },
      }),
    );
    reporter
      ..engineVersion = (() => 'xcross 2.1.0')
      ..projectPath = (() => dir.path);
    final jobs = JobCenter(
      launcher: FakeLauncher(
        onStart: (process, arguments) async {
          process.out('error: [build.link] ld: framework not found');
          await process.exit(arguments.first == 'flutter' ? 1 : 2);
        },
      ),
      invocation: () => const XcrossInvocation.binary(),
    )..onFinished = reporter.jobFinished;
    await jobs.run('Version', XcrossCommands.version()).done;
    await pumpEventQueue();
    expect(reporter.pending, isNull, reason: 'a failed status read is normal');

    await jobs
        .run('Build & Run', XcrossCommands.build(mode: BuildMode.release))
        .done;
    await pumpEventQueue();
    final r = reporter.pending!;
    expect(r.kind, ReportKind.build);
    expect(r.engineVersion, 'xcross 2.1.0');
    expect(r.detail['plugins'], ['firebase_core-3.1.0']);
  });

  test('offline: a report the user agreed to is kept and sent at the next '
      'start', () async {
    final dir = Directory.systemTemp.createTempSync('reporter_outbox');
    addTearDown(() => dir.deleteSync(recursive: true));
    final outbox = File(p.join(dir.path, 'reports-outbox.json'));
    sender.result = SendResult.failed;
    final r1 = ErrorReporter(
      settings: settings,
      sender: sender,
      outbox: outbox,
    );
    r1.reportError(StateError('x'), stack('a'), source: 'flutter');
    expect(await r1.send(r1.pending!, note: 'n'), SendResult.failed);
    expect(outbox.existsSync(), isTrue);

    // The next start, online.
    final next = FakeSender();
    final r2 = ErrorReporter(settings: settings, sender: next, outbox: outbox);
    await r2.flushOutbox();
    expect(next.sent.single.note, 'n');
    expect(next.sent.single.title, 'Bad state: x');
    expect(outbox.existsSync(), isFalse);

    // A refusal is not kept.
    sender.result = SendResult.refused;
    final r3 = ErrorReporter(
      settings: settings,
      sender: sender,
      outbox: outbox,
    );
    r3.reportError(StateError('y'), stack('b'), source: 'flutter');
    await r3.send(r3.pending!);
    expect(outbox.existsSync(), isFalse);
  });

  group('the wire', () {
    late List<({Uri url, Map<String, Object?> body, Map<String, String> h})>
    calls;
    var status = 201;

    ReportSender wire({String? token}) => ReportSender(
      baseUrl: Uri.parse('https://abc.supabase.co'),
      publishableKey: 'pk_public',
      accessToken: () async => token,
      http: (url, body, headers) async {
        calls.add((url: url, body: body, h: headers));
        return (status: status, body: null);
      },
    );

    setUp(() {
      calls = [];
      status = 201;
    });

    final report = ErrorReport.fromError(
      StateError('x'),
      stack('a'),
      scrubber: ReportScrubber(),
      source: 'flutter',
      appVersion: '2026-11-10',
    );

    test(
      'posts only the report fields, with the session when signed in',
      () async {
        expect(await wire(token: 'jwt-1').send(report), SendResult.sent);
        final c = calls.single;
        expect(c.url.toString(), 'https://abc.supabase.co/functions/v1/report');
        expect(c.h, {
          'apikey': 'pk_public',
          'content-type': 'application/json',
          'authorization': 'Bearer jwt-1',
        });
        expect(ErrorReport.fields.containsAll(c.body.keys), isTrue);
        expect(c.body.containsKey('email'), isFalse);

        await wire().send(report);
        expect(calls.last.h.containsKey('authorization'), isFalse);
      },
    );

    test(
      '400 and 413 are refusals; 429, 5xx and no network are failures',
      () async {
        status = 413;
        expect(await wire().send(report), SendResult.refused);
        status = 429;
        expect(await wire().send(report), SendResult.failed);
        status = 500;
        expect(await wire().send(report), SendResult.failed);
        final broken = ReportSender(
          baseUrl: Uri.parse('https://abc.supabase.co'),
          publishableKey: 'pk',
          http: (_, _, _) async => throw const SocketException('offline'),
        );
        expect(await broken.send(report), SendResult.failed);
      },
    );

    test('the real HTTP client sends "…", "✔" and Arabic as UTF-8 '
        '(2026-11-12: such reports stayed in the outbox)', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? got;
      int? length;
      server.listen((r) async {
        final bytes = await r.fold<List<int>>([], (a, b) => a..addAll(b));
        length = r.headers.contentLength;
        got = utf8.decode(bytes);
        r.response.statusCode = 201;
        r.response.write('{"ok":true,"id":"1"}');
        await r.response.close();
      });
      final real = ReportSender(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        publishableKey: 'pk',
      );
      const text = 'Compiling failed at "Step ✔ ✖"… خطأ';
      final sent = ErrorReport(
        kind: ReportKind.build,
        signature: 'sig',
        title: text,
        message: text,
      );
      expect(await real.send(sent), SendResult.sent);
      expect((jsonDecode(got!) as Map)['title'], text);
      expect(length, utf8.encode(got!).length);
    });
  });
}
