// Feature 051: the iOS setup check, its fixes, and the upload gate.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/design_system.dart';
import 'package:xeasy_studio/features/setup_check/setup_check_page.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/state/setup_check.dart';

import '../support/fake_launcher.dart';
import 'app_test.dart' show settle, go;

Map<String, Object?> _row(
  String id,
  String label,
  String? value, {
  String status = 'ok',
  String? message,
  String? code,
  bool secret = false,
}) => {
  'id': id,
  'label': label,
  'value': value,
  'status': status,
  'message': ?message,
  'code': ?code,
  if (secret) 'secret': true,
};

String _inspect({
  String bundleId = 'com.example.app',
  int build = 19,
  bool firebaseWrong = false,
}) => jsonEncode({
  'v': 1,
  'type': 'project_inspect',
  'project': '/p',
  'bundleId': bundleId,
  'teamId': 'TEAM123456',
  'version': '2.4.4',
  'build': build,
  'errors': firebaseWrong ? 1 : 0,
  'warnings': 0,
  'groups': [
    {
      'id': 'app',
      'title': 'App',
      'items': [
        _row('bundle_id', 'Bundle ID', bundleId),
        _row('team_id', 'Team ID', 'TEAM123456'),
        _row('version', 'Version', '2.4.4 ($build)'),
      ],
    },
    {
      'id': 'firebase',
      'title': 'Firebase (iOS app)',
      'items': [
        _row(
          'plist_bundle_id',
          'Plist bundle ID',
          firebaseWrong ? 'com.old.app' : bundleId,
          status: firebaseWrong ? 'error' : 'ok',
          code: firebaseWrong ? 'firebase.bundle_mismatch' : null,
          message: firebaseWrong ? 'Firebase is set up for com.old.app' : null,
        ),
        _row('firebase_app_id', 'Firebase iOS app', '1:1:ios:a'),
        _row(
          'firebase_api_key',
          'iOS API key',
          'AIzaSECRETKEY123',
          status: 'info',
          secret: true,
        ),
      ],
    },
  ],
});

String _app({bool found = true}) => jsonEncode({
  'v': 1,
  'type': 'appstore_app',
  'found': found,
  'id': found ? '6745820569' : null,
  'name': 'Reshape',
  'bundleId': 'com.example.app',
  if (!found) 'newAppUrl': 'https://appstoreconnect.apple.com/apps',
});

String _testflight(List<int> builds) => jsonEncode({
  'v': 1,
  'type': 'testflight_status',
  'appId': '6745820569',
  'bundleId': 'com.example.app',
  'builds': [
    for (final b in builds) {'version': '2.4.4', 'buildNumber': '$b'},
  ],
});

class _Script {
  String inspect = _inspect();

  /// null: no key saved (the command fails).
  String? app = _app();
  List<int> builds = const [18];
}

Future<(FakeLauncher, StudioServices)> _pump(
  WidgetTester tester,
  String project,
  _Script script,
) async {
  await tester.binding.setSurfaceSize(const Size(1600, 4000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final launcher = FakeLauncher(
    onStart: (process, arguments) async {
      final command = arguments.join(' ');
      if (command == XcrossCommands.projectInspect().join(' ')) {
        process.out(script.inspect);
      }
      if (command == XcrossCommands.appStoreApp().join(' ')) {
        if (script.app case final app?) {
          process.out(app);
        } else {
          process.err('error: No App Store Connect API key is saved.');
          await process.exit(1);
          return;
        }
      }
      if (command == XcrossCommands.testflightBuildsOf('2.4.4').join(' ')) {
        process.out(_testflight(script.builds));
      }
      if (command.startsWith('project set-bundle-id')) {
        final dry = command.contains('--dry-run');
        process.out(
          jsonEncode({
            'v': 1,
            'type': 'project_bundle_id_change',
            'bundleId': arguments[2],
            'previous': 'com.example.app',
            'dryRun': dry,
            'files': [
              {'path': 'ios/Runner.xcodeproj/project.pbxproj', 'changes': 5},
            ],
          }),
        );
        if (!dry) script.inspect = _inspect(bundleId: arguments[2]);
      }
      if (command.startsWith('project version --build')) {
        process.out(
          jsonEncode({
            'v': 1,
            'type': 'project_version',
            'version': '2.4.4',
            'build': int.parse(arguments[3]),
            'changed': true,
          }),
        );
        script.inspect = _inspect(build: int.parse(arguments[3]));
      }
      await process.exit(0);
    },
  );
  final settings = Settings()
    ..skipRequirementsAtLaunch = true
    ..projectPath = project;
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => const XcrossInvocation.binary(),
  );
  final services = StudioServices(
    host: HostPlatform.current(),
    launcher: launcher,
    settings: settings,
    jobs: jobs,
    logs: LogSession(jobs, notifyEvery: Duration.zero),
  );
  await tester.pumpWidget(StudioApp(services: services));
  await settle(tester);
  return (launcher, services);
}

/// Opens the check from Release (classic layout).
Future<void> _open(WidgetTester tester) async {
  await go(tester, 'Release');
  await settle(tester);
  await tester.tap(find.widgetWithText(XButton, 'iOS setup check'));
  await settle(tester, 10);
  expect(find.byType(SetupCheckPage), findsOneWidget);
}

void main() {
  late Directory project;
  setUp(() {
    project = Directory.systemTemp.createTempSync('studio-051-');
    File('${project.path}/pubspec.yaml')
        .writeAsStringSync('name: demo\nversion: 2.4.4+19\n');
    Directory('${project.path}/ios').createSync();
  });
  tearDown(() => project.deleteSync(recursive: true));

  List<String> commands(FakeLauncher launcher) => [
    for (final start in launcher.starts) start.arguments.join(' '),
  ];

  test('AC-051-6 the events and commands', () {
    final report =
        XcrossEvent.tryParse(_inspect(firebaseWrong: true))!
            as ProjectInspectReport;
    expect(report.bundleId, 'com.example.app');
    expect(report.build, 19);
    expect(report.sections.map((s) => s.id), ['app', 'firebase']);
    final wrong = report.sections[1].rows.first;
    expect(wrong.status, InspectStatus.error);
    expect(wrong.code, 'firebase.bundle_mismatch');
    expect(report.sections[1].rows.last.secret, isTrue);
    final app = XcrossEvent.tryParse(_app())! as AppStoreApp;
    expect(app.found, isTrue);
    expect(app.id, '6745820569');
    expect(XcrossCommands.projectSetBundleId('com.a.b', dryRun: true), [
      'project',
      'set-bundle-id',
      'com.a.b',
      '--dry-run',
      '--json',
    ]);
    expect(XcrossCommands.projectFirebaseImport('C:/x.plist'), [
      'project',
      'firebase-import',
      'C:/x.plist',
      '--json',
    ]);
  });

  testWidgets('AC-051-7 the page shows every value, keys hidden, and Ready '
      'when nothing is wrong', (tester) async {
    final (launcher, _) = await _pump(tester, project.path, _Script());
    await _open(tester);
    expect(find.text('Ready for the App Store'), findsOneWidget);
    expect(find.text('com.example.app'), findsWidgets);
    expect(find.text('TEAM123456'), findsOneWidget);
    expect(find.text('Reshape · Apple ID 6745820569'), findsOneWidget);
    expect(find.text('Latest 2.4.4 (18)'), findsOneWidget);
    // The key is hidden until shown; copy is always there.
    expect(find.text('AIzaSECRETKEY123'), findsNothing);
    expect(find.text('AIza…123'), findsOneWidget);
    await tester.tap(find.byTooltip('Show'));
    await settle(tester);
    expect(find.text('AIzaSECRETKEY123'), findsOneWidget);
    // Read in the project folder.
    expect(
      launcher.starts
          .where((s) => s.arguments.take(2).join(' ') == 'project inspect')
          .every((s) => s.workingDirectory == project.path),
      isTrue,
    );
  });

  testWidgets('AC-051-8 a build TestFlight already has is a problem with a '
      'one-click fix', (tester) async {
    final script = _Script()..builds = const [18, 19];
    final (launcher, _) = await _pump(tester, project.path, script);
    await _open(tester);
    expect(find.text('1 problem block the upload'), findsOneWidget);
    await tester.tap(find.widgetWithText(XButton, 'Set build to 20'));
    await settle(tester, 10);
    expect(
      commands(launcher),
      contains(XcrossCommands.projectVersion(build: '20').join(' ')),
    );
    expect(find.text('Ready for the App Store'), findsOneWidget);
  });

  testWidgets('AC-051-9 change the bundle ID: preview, confirm, re-check', (
    tester,
  ) async {
    final script = _Script()..inspect = _inspect(firebaseWrong: true);
    final (launcher, _) = await _pump(tester, project.path, script);
    await _open(tester);
    expect(find.text('Firebase is set up for com.old.app'), findsOneWidget);
    await tester.tap(find.widgetWithText(XButton, 'Change…'));
    await settle(tester);
    await tester.enterText(
      find.byKey(const Key('bundle-id-field')),
      'com.masadertech.Reshape',
    );
    await tester.tap(find.byKey(const Key('bundle-id-next')));
    await settle(tester, 8);
    expect(
      commands(launcher),
      contains(
        XcrossCommands.projectSetBundleId(
          'com.masadertech.Reshape',
          dryRun: true,
        ).join(' '),
      ),
    );
    expect(
      find.textContaining('ios/Runner.xcodeproj/project.pbxproj'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(XButton, 'Change bundle ID'));
    await settle(tester, 10);
    expect(
      commands(launcher),
      contains(
        XcrossCommands.projectSetBundleId('com.masadertech.Reshape').join(' '),
      ),
    );
    expect(find.text('com.masadertech.Reshape'), findsWidgets);
  });

  testWidgets('AC-051-10 without a key the App Store rows say how to check', (
    tester,
  ) async {
    final script = _Script()..app = null;
    final (launcher, _) = await _pump(tester, project.path, script);
    await _open(tester);
    expect(find.text('Ready for the App Store'), findsOneWidget);
    expect(
      find.text('Not checked: No App Store Connect API key is saved.'),
      findsOneWidget,
    );
    expect(
      commands(launcher).where((c) => c.startsWith('testflight')),
      isEmpty,
    );
  });

  testWidgets('AC-051-11 no App Store app for the bundle ID offers to create '
      'it', (tester) async {
    final script = _Script()..app = _app(found: false);
    await _pump(tester, project.path, script);
    await _open(tester);
    expect(find.text('1 problem block the upload'), findsOneWidget);
    expect(
      find.widgetWithText(XButton, 'Open App Store Connect'),
      findsOneWidget,
    );
  });

  testWidgets('AC-051-12 Upload is refused while the check shows a problem, '
      'and opens the check', (tester) async {
    final script = _Script()..inspect = _inspect(firebaseWrong: true);
    final (launcher, _) = await _pump(tester, project.path, script);
    await go(tester, 'Release');
    await settle(tester);
    await tester.tap(find.widgetWithText(XButton, 'Upload'));
    await settle(tester, 10);
    expect(find.text('Fix the iOS setup before uploading'), findsOneWidget);
    expect(
      find.textContaining('Plist bundle ID: Firebase is set up for'),
      findsOneWidget,
    );
    expect(commands(launcher).where((c) => c.startsWith('publish')), isEmpty);
    await tester.tap(find.widgetWithText(XButton, 'Open the setup check'));
    await settle(tester, 10);
    expect(find.byType(SetupCheckPage), findsOneWidget);
  });

  testWidgets('AC-051-13 the Project page has a Setup check tab next to '
      'Plugins', (tester) async {
    await _pump(tester, project.path, _Script());
    await go(tester, 'Project');
    await settle(tester);
    await tester.tap(find.text('Setup check'));
    await settle(tester, 10);
    final page = tester.widget<SetupCheckPage>(find.byType(SetupCheckPage));
    expect(page.embedded, isTrue);
    expect(find.text('Ready for the App Store'), findsOneWidget);
    expect(find.text('TEAM123456'), findsOneWidget);
  });

  test('AC-051-12 a check that could not run never blocks an upload', () {
    const result = SetupCheckResult(project: '/p', problem: 'no such command');
    expect(result.blocksUpload, isFalse);
  });
}
