// Error reports (owner request 2026-11-11): what a report holds, what is
// masked, and which failures are reported.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/cli/secret_redactor.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/reports/error_report.dart';
import 'package:xeasy_studio/src/state/job.dart';

import '../support/fake_launcher.dart';

/// Runs [command] to the end with [lines] on stdout and [code] as the exit.
Future<Job> finishedJob(
  List<String> command,
  List<String> lines, {
  int code = 1,
  String title = 'Build & Run',
  String? refusal,
}) async {
  final launcher = FakeLauncher(
    onStart: (process, _) async {
      lines.forEach(process.out);
      await process.exit(code);
    },
  );
  final job = Job(
    title: title,
    command: command,
    invocation: const XcrossInvocation.binary(),
    launcher: launcher,
    structured: true,
    refusal: refusal,
  );
  await job.start();
  return job;
}

List<String> podFailure(String user, [int n = 1]) => [
  '{"v":1,"type":"step","name":"Resolving dependencies","status":"start"}',
  '{"v":1,"type":"step","name":"Resolving dependencies","status":"done","elapsedMs":900}',
  '{"v":1,"type":"step","name":"pod install","status":"start"}',
  'Reading C:\\Users\\$user\\AppData\\Local\\Pub\\Cache\\hosted\\camera-0.10.5\\ios',
  '{"v":1,"type":"error","code":"build.pods_failed","message":"CocoaPods could not find a spec for camera_avfoundation (1.2.$n)"}',
  '{"v":1,"type":"step","name":"pod install","status":"failed","message":"pod install failed"}',
  '{"v":1,"type":"done","exitCode":1}',
];

void main() {
  test('only builds and setups are reported, not checks and status reads', () {
    expect(
      reportKindOf(XcrossCommands.build(mode: BuildMode.release)),
      ReportKind.build,
    );
    expect(
      reportKindOf(XcrossCommands.run(mode: BuildMode.debug)),
      ReportKind.build,
    );
    expect(reportKindOf(XcrossCommands.appStoreBuild()), ReportKind.build);
    expect(reportKindOf(XcrossCommands.install('a.ipa')), ReportKind.build);
    expect(reportKindOf(XcrossCommands.publish()), ReportKind.build);
    expect(
      reportKindOf(XcrossCommands.iosPrepare(project: 'x')),
      ReportKind.build,
    );
    expect(reportKindOf(XcrossCommands.setupDirect()), ReportKind.setup);
    expect(reportKindOf(XcrossCommands.sdkInstall('x.xip')), ReportKind.setup);
    expect(
      reportKindOf(XcrossCommands.flutterSdkInstall('3.27.1')),
      ReportKind.setup,
    );
    for (final quiet in [
      XcrossCommands.version(),
      XcrossCommands.devices(),
      XcrossCommands.doctor(),
      XcrossCommands.flutterSdkList(),
      XcrossCommands.authStatus(),
      XcrossCommands.releaseGate(),
      XcrossCommands.iconsCheck(),
    ]) {
      expect(reportKindOf(quiet), isNull, reason: quiet.join(' '));
    }
  });

  group('the scrubber', () {
    final s = ReportScrubber(pcName: 'DESKTOP-AB12');

    test('masks the user folder, also JSON-escaped and on Linux/macOS', () {
      expect(
        s.scrub(r'C:\Users\Ahmed Ali\proj\ios'),
        r'C:\Users\<user>\proj\ios',
      );
      expect(
        s.scrub(r'"path":"C:\\Users\\ahmed\\x"'),
        r'"path":"C:\\Users\\<user>\\x"',
      );
      expect(s.scrub('/home/ahmed/flutter/bin'), '/home/<user>/flutter/bin');
      expect(s.scrub('/Users/ahmed/Library'), '/Users/<user>/Library');
    });

    test('masks emails, ids, device ids, tokens, the PC name, secrets', () {
      SecretRedactor.registerProcessSecret('XE-LICENCE-KEY-1234');
      addTearDown(
        () => SecretRedactor.unregisterProcessSecret('XE-LICENCE-KEY-1234'),
      );
      final out = s.scrub(
        'apple id dev@example.com issuer 69a6de70-03db-47e3-e053-5b8c7c11a4d1 '
        'phone 00008020-001A2B3C4D5E6F70 on desktop-ab12 '
        'Authorization: Bearer abcdefghijklmnopqrstuvwxyz '
        'jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJlLXZhbHVl '
        'key XE-LICENCE-KEY-1234 --password=hunter2',
      );
      expect(out, isNot(contains('dev@example.com')));
      expect(out, isNot(contains('69a6de70')));
      expect(out, isNot(contains('001A2B3C4D5E6F70')));
      expect(out, isNot(contains('desktop-ab12')));
      expect(out, isNot(contains('abcdefghijklmnop')));
      expect(out, isNot(contains('eyJhbGci')));
      expect(out, isNot(contains('XE-LICENCE-KEY-1234')));
      expect(out, isNot(contains('hunter2')));
      expect(out, contains('<email>'));
      expect(out, contains('<pc>'));
    });
  });

  group('a failed build', () {
    test('has the failed step, the first error, the log, masked', () async {
      final job = await finishedJob(
        XcrossCommands.build(mode: BuildMode.release),
        podFailure('ahmed'),
      );
      final r = ErrorReport.fromJob(
        job,
        scrubber: ReportScrubber(),
        plugins: const ['camera_avfoundation-0.9.13'],
        appVersion: '2026-11-10',
        engineVersion: 'xcross 2.1.0',
        os: 'windows 11',
      )!;
      expect(r.kind, ReportKind.build);
      expect(r.title, 'Build & Run failed at "pod install"');
      expect(r.message, contains('[build.pods_failed] CocoaPods could not'));
      expect(r.detail['failedStep'], 'pod install');
      expect(r.detail['exitCode'], 1);
      expect(r.detail['command'], 'xcross flutter build --release --ipa');
      expect(r.detail['plugins'], ['camera_avfoundation-0.9.13']);
      final log = (r.detail['log']! as List).join('\n');
      expect(log, contains(r'C:\Users\<user>\AppData'));
      expect(log, isNot(contains('ahmed')));
      expect((r.detail['steps']! as List).last, {
        'name': 'pod install',
        'status': 'failed',
        'message': 'pod install failed',
      });
      // Exactly the fields the server accepts.
      expect(ErrorReport.fields.containsAll(r.toJson().keys), isTrue);
      expect(r.toJson()['app'], {
        'version': '2026-11-10',
        'engine': 'xcross 2.1.0',
        'os': 'windows 11',
      });
      expect(jsonDecode(r.preview), r.toJson());
    });

    test('the same problem on two PCs has one signature', () async {
      final a = ErrorReport.fromJob(
        await finishedJob(
          XcrossCommands.build(mode: BuildMode.release),
          podFailure('ahmed'),
        ),
        scrubber: ReportScrubber(),
      )!;
      final b = ErrorReport.fromJob(
        await finishedJob(
          XcrossCommands.build(mode: BuildMode.release),
          podFailure('mona', 7),
        ),
        scrubber: ReportScrubber(),
      )!;
      expect(a.signature, b.signature);
      expect(a.signature, matches(RegExp(r'^[a-f0-9]{32}$')));
      // Without an error code, the error text decides, without its numbers.
      final c = ErrorReport.fromJob(
        await finishedJob(XcrossCommands.setupDirect(), [
          'error: download failed after 3 tries (C:\\Users\\a\\x.zip)',
        ], title: 'Install Swift'),
        scrubber: ReportScrubber(),
      )!;
      final d = ErrorReport.fromJob(
        await finishedJob(XcrossCommands.setupDirect(), [
          'error: download failed after 5 tries (C:\\Users\\b\\y.zip)',
        ], title: 'Install Swift'),
        scrubber: ReportScrubber(),
      )!;
      expect(c.kind, ReportKind.setup);
      expect(c.title, 'Install Swift failed');
      expect(c.signature, d.signature);
      expect(c.signature, isNot(a.signature));
    });

    test('a success, a refusal by the plan, or a status read is not', () async {
      final ok = await finishedJob(
        XcrossCommands.build(mode: BuildMode.release),
        const [],
        code: 0,
      );
      expect(ErrorReport.fromJob(ok, scrubber: ReportScrubber()), isNull);
      final refused = await finishedJob(
        XcrossCommands.build(mode: BuildMode.release),
        const [],
        refusal: 'This needs Pro.',
      );
      expect(refused.status, JobStatus.failed);
      expect(ErrorReport.fromJob(refused, scrubber: ReportScrubber()), isNull);
      final devices = await finishedJob(XcrossCommands.devices(), const []);
      expect(ErrorReport.fromJob(devices, scrubber: ReportScrubber()), isNull);
    });

    test('keeps only the last lines of a long log', () async {
      final job = await finishedJob(
        XcrossCommands.build(mode: BuildMode.debug),
        [
          for (var i = 0; i < 600; i++) 'line $i ${'x' * 600}',
          'error: linker failed',
        ],
      );
      final r = ErrorReport.fromJob(job, scrubber: ReportScrubber())!;
      final log = r.detail['log']! as List;
      expect(log.length, inInclusiveRange(100, ErrorReport.maxLogLines));
      expect(
        log.fold<int>(0, (n, l) => n + (l as String).length),
        lessThanOrEqualTo(ErrorReport.maxLogChars),
      );
      expect(log.last, 'error: linker failed');
      expect(
        log.every((l) => (l as String).length <= ErrorReport.maxLineLength + 1),
        isTrue,
      );
      expect(utf8.encode(jsonEncode(r.toJson())).length, lessThan(64 * 1024));
    });

    test('an error carrying the tool output keeps its cause from the end '
        '(2026-11-12: the report showed only the cut command line)', () async {
      List<String> swiftFailure(String cause) => [
        '{"v":1,"type":"step","name":"Building Flutter plugins (Swift Package '
            'Manager)","status":"start"}',
        jsonEncode({
          'v': 1,
          'type': 'error',
          'message':
              'command failed (1): C:\\Users\\ahmed\\swift-package.EXE '
              '${'-Xmanifest x ' * 40}resolve\n'
              "warning: '-Xmanifest' option is deprecated\n"
              'Updating https://github.com/firebase/firebase-ios-sdk\n'
              '$cause\n',
        }),
        '{"v":1,"type":"step","name":"Building Flutter plugins (Swift Package '
            'Manager)","status":"failed"}',
        '{"v":1,"type":"done","exitCode":1}',
      ];
      const versions =
          "error: Dependencies could not be resolved because 'firebase-ios-sdk' "
          "13.0.0 depends on 'gtm-session-fetcher' 4.0.0..<6.0.0 and no "
          "versions of 'gtm-session-fetcher' match the requirement.";
      const tree =
          "error: the package at '\\' cannot be accessed (Couldn't read "
          "'11.3.2': fatal: not a tree object)";
      Future<ErrorReport> report(String cause) async => ErrorReport.fromJob(
        await finishedJob(
          XcrossCommands.appStoreBuild(),
          swiftFailure(cause),
          title: 'App Store build',
        ),
        scrubber: ReportScrubber(),
      )!;
      final r = await report(versions);
      final message = r.message!.split('\n');
      expect(message, hasLength(2));
      expect(message.first, contains('command failed (1)'));
      expect(message.first, isNot(contains('ahmed')));
      expect(message.last, startsWith('error: Dependencies could not be'));
      final log = (r.detail['log']! as List).cast<String>();
      expect(log, contains(contains('no versions of')));
      expect(log, contains('Updating https://github.com/firebase/firebase-ios-sdk'));
      // A different cause behind the same failed command is another problem.
      expect((await report(tree)).signature, isNot(r.signature));
      expect((await report(versions)).signature, r.signature);
    });

    test('a Dart compile error is named as the cause (spec 045 report 2)', () async {
      final job = await finishedJob(XcrossCommands.run(mode: BuildMode.release), [
        jsonEncode({
          'v': 1,
          'type': 'error',
          'message':
              'command failed (254): "D:\\flutter\\dartaotruntime.exe" '
              '${'--sdk-root x ' * 30}\n'
              'lib/main.dart:12:5: Error: The getter \'foo\' isn\'t defined.\n'
              'lib/other.dart:3:1: Error: Expected a declaration.\n',
        }),
        '{"v":1,"type":"done","exitCode":1}',
      ], title: 'Run (release)');
      final r = ErrorReport.fromJob(job, scrubber: ReportScrubber())!;
      expect(
        r.message!.split('\n').last,
        startsWith("lib/main.dart:12:5: Error: The getter 'foo'"),
      );
    });
  });

  test('an app error: the first frames of our code decide the signature, '
      'not line numbers', () {
    StackTrace stackAt(int line) => StackTrace.fromString(
      '#0      Widget.build (package:xeasy_studio/features/a.dart:$line:7)\n'
      '#1      Element.rebuild (package:flutter/src/widgets/framework.dart:1:2)\n'
      '#2      Shell.go (package:xeasy_studio/app/shell.dart:${line + 1}:3)',
    );
    final error = StateError('Bad state at C:\\Users\\ahmed\\x');
    final a = ErrorReport.fromError(
      error,
      stackAt(10),
      scrubber: ReportScrubber(),
      source: 'flutter',
      context: 'building Shell',
    );
    final b = ErrorReport.fromError(
      error,
      stackAt(42),
      scrubber: ReportScrubber(),
      source: 'platform',
    );
    expect(a.kind, ReportKind.crash);
    expect(a.title, r'Bad state: Bad state at C:\Users\<user>\x');
    expect(a.signature, b.signature);
    expect(a.detail['error'], 'StateError');
    expect(a.detail['source'], 'flutter');
    expect(a.detail['context'], 'building Shell');
    expect(a.detail['stack'], contains('package:xeasy_studio/app/shell.dart'));
    final other = ErrorReport.fromError(
      ArgumentError('x'),
      stackAt(10),
      scrubber: ReportScrubber(),
      source: 'flutter',
    );
    expect(other.signature, isNot(a.signature));
  });

  test('native plugins: names and versions from Flutter\'s own file, never '
      'a path', () {
    final dir = Directory.systemTemp.createTempSync('report_plugins');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(nativePluginsOf(dir.path), isEmpty);
    File(p.join(dir.path, '.flutter-plugins-dependencies')).writeAsStringSync(
      jsonEncode({
        'plugins': {
          'ios': [
            {
              'name': 'camera_avfoundation',
              'path': r'C:\Users\ahmed\AppData\Local\Pub\Cache\hosted\pub.dev\camera_avfoundation-0.9.13+1\\',
              'native_build': true,
            },
            {
              'name': 'my_local_plugin',
              'path': r'D:\work\secret-client\my_local_plugin\\',
            },
          ],
          'android': [
            {'name': 'ignored', 'path': '/x'},
          ],
        },
      }),
    );
    expect(nativePluginsOf(dir.path), [
      'camera_avfoundation-0.9.13+1',
      'my_local_plugin',
    ]);
    File(p.join(dir.path, '.flutter-plugins-dependencies'))
        .writeAsStringSync('not json');
    expect(nativePluginsOf(dir.path), isEmpty);
    expect(nativePluginsOf(null), isEmpty);
  });
}
