// Every engine release reaches customers: when the public release has a newer
// engine than the one the app installed, builds and uploads wait until it is
// updated (one click), and a failed update never stops anyone working.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/features/onboarding/engine_update_banner.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/engine/engine_installer.dart';
import 'package:xeasy_studio/src/engine/sha256.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/requirements.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

const _asset = 'xcross-windows-x64.zip';

/// The public release, in memory. Change [bytes] to publish a new engine.
class _Release implements ReleaseFetcher {
  _Release(String engine) : bytes = utf8.encode(engine);
  List<int> bytes;
  bool offline = false;

  /// The download arrives damaged (its SHA-256 does not match).
  bool damaged = false;
  final requests = <String>[];

  @override
  Future<String> getText(Uri uri) async {
    requests.add(uri.toString());
    if (offline) throw const SocketException('no route to host');
    return '${Sha256.hex(bytes)}  $_asset\n';
  }

  /// No tag: these tests cover the checksum comparison.
  @override
  Future<Uri?> redirectOf(Uri uri) async => null;

  @override
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  }) async {
    requests.add(uri.toString());
    if (offline) throw const SocketException('no route to host');
    destination.writeAsBytesSync(damaged ? utf8.encode('damaged') : bytes);
  }
}

/// `tar -xf` that "extracts" bin/xcross.exe.
FakeLauncher _tar() => FakeLauncher(
  onStart: (process, arguments) async {
    final into = arguments[arguments.indexOf('-C') + 1];
    File(p.join(into, 'bin', 'xcross.exe'))
      ..createSync(recursive: true)
      ..writeAsStringSync('engine');
    await process.exit(0);
  },
);

/// The app's engine: answers who it is; every other command succeeds.
FakeLauncher _engine() => FakeLauncher(
  onStart: (process, arguments) async {
    final command = arguments.join(' ');
    if (command == '--version') process.out('xcross 2.0.9');
    if (command == XcrossCommands.engineInfo().join(' ')) {
      process.out(
        '{"v":1,"type":"engine_info","engine":"xcross-studio",'
        '"protocol":1,"version":"2.0.9"}',
      );
    }
    await process.exit(0);
  },
);

class _Rig {
  _Rig(Directory config) {
    launcher = _engine();
    settings = Settings()..skipRequirementsAtLaunch = true;
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => settings.effectiveInvocation,
    );
    services = StudioServices(
      host: HostPlatform.current(),
      launcher: launcher,
      settings: settings,
      jobs: jobs,
      logs: LogSession(jobs, notifyEvery: Duration.zero),
      engineInstaller: EngineInstaller(
        fetcher: release,
        launcher: _tar(),
        configDirectory: config.path,
        asset: _asset,
        windows: true,
      ),
    );
  }

  final release = _Release('engine 1');
  late final FakeLauncher launcher;
  late final Settings settings;
  late final StudioServices services;

  RequirementsController get requirements => services.requirements;

  /// Installs the current release, as Setup does.
  Future<void> install() async {
    expect(await requirements.installEngine(), isTrue);
    expect(settings.managedXcross, isNotNull);
  }

  Future<Job> build() async {
    final job = services.jobs.run('Build', XcrossCommands.appStoreBuild());
    await job.done;
    return job;
  }

  String textOf(Job job) => job.lines.map((l) => l.text).join('\n');
}

void main() {
  late Directory config;
  setUp(() => config = Directory.systemTemp.createTempSync('studio-update-'));
  tearDown(() => config.deleteSync(recursive: true));

  test('a newer engine release holds builds and uploads back until it is '
      'updated', () async {
    final rig = _Rig(config);
    await rig.install();
    await rig.requirements.checkEngineUpdate();
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.upToDate);
    expect(rig.requirements.engineUpdateReason, isNull);

    rig.release.bytes = utf8.encode('engine 2'); // a fix is released
    await rig.requirements.checkEngineUpdate();
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.available);
    expect(
      rig.requirements.engineUpdateReason,
      contains('Update the xcross engine first'),
    );
    final row = rig.requirements.row(RequirementId.engine);
    expect(row.state, RequirementState.needsYou);
    expect(row.detail, contains('new version with build fixes'));

    for (final command in [
      XcrossCommands.appStoreBuild(),
      XcrossCommands.publish(ipa: 'app.ipa'),
    ]) {
      final job = rig.services.jobs.run('Refused', command);
      expect(await job.done, JobStatus.failed);
      expect(rig.textOf(job), contains('Update the xcross engine first'));
    }
    expect(
      rig.launcher.starts.map((s) => s.arguments.join(' ')),
      isNot(anyElement(anyOf(startsWith('flutter build'), startsWith('publish')))),
    );
    // Looking around still works.
    expect(
      await rig.services.jobs.run('Doctor', XcrossCommands.doctor()).done,
      JobStatus.succeeded,
    );

    expect(await rig.requirements.updateEngine(), isTrue);
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.upToDate);
    expect(rig.requirements.engineUpdateReason, isNull);
    expect(rig.requirements.row(RequirementId.engine).ready, isTrue);
    final job = await rig.build();
    expect(job.status, JobStatus.succeeded);
  });

  test('a failed update never stops anyone working', () async {
    final rig = _Rig(config);
    await rig.install();
    rig.release.bytes = utf8.encode('engine 2');
    await rig.requirements.checkEngineUpdate();
    expect(rig.requirements.engineUpdateReason, isNotNull);

    rig.release.damaged = true;
    expect(await rig.requirements.updateEngine(), isFalse);
    expect(rig.requirements.engineUpdateFailed, isTrue);
    expect(rig.requirements.engineUpdateReason, isNull);
    expect((await rig.build()).status, JobStatus.succeeded);

    // A later try that works clears it.
    rig.release.damaged = false;
    expect(await rig.requirements.updateEngine(), isTrue);
    expect(rig.requirements.engineUpdateFailed, isFalse);
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.upToDate);
  });

  test('offline: nothing is held back, and what a check found is kept',
      () async {
    final rig = _Rig(config);
    await rig.install();
    rig.release.offline = true;
    await rig.requirements.checkEngineUpdate();
    expect(
      rig.requirements.engineUpdate,
      EngineUpdateStatus.upToDate,
      reason: 'just installed from the release',
    );
    expect(rig.requirements.engineUpdateReason, isNull);

    rig.release
      ..offline = false
      ..bytes = utf8.encode('engine 2');
    await rig.requirements.checkEngineUpdate();
    rig.release.offline = true;
    await rig.requirements.checkEngineUpdate();
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.available);
  });

  test('an hourly check asks again only when the last answer is old',
      () async {
    final rig = _Rig(config);
    await rig.install();
    await rig.requirements.checkEngineUpdate();
    final asked = rig.release.requests.length;
    await rig.requirements.checkEngineUpdate(ifStale: true);
    expect(rig.release.requests.length, asked);
    await rig.requirements.checkEngineUpdate();
    expect(rig.release.requests.length, asked + 1);
  });

  test('an engine chosen by hand (a developer build) is never held back',
      () async {
    final rig = _Rig(config);
    await rig.install();
    rig.release.bytes = utf8.encode('engine 2');
    await rig.settings.update(
      (s) => s.invocation = const XcrossInvocation.binary(r'C:\dev\xcross.exe'),
    );
    final asked = rig.release.requests.length;
    await rig.requirements.checkEngineUpdate();
    expect(rig.release.requests.length, asked, reason: 'nothing is asked');
    expect(rig.requirements.engineUpdate, EngineUpdateStatus.unknown);
    expect(rig.requirements.engineUpdateReason, isNull);
  });

  testWidgets('the banner offers the update, and says when it failed',
      (tester) async {
    final rig = _Rig(config);
    await tester.runAsync(() async {
      await rig.install();
      await rig.requirements.checkEngineUpdate();
    });
    Widget banner({bool taskRunning = false}) => MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: rig.requirements,
          builder: (context, _) => EngineUpdateBanner(
            requirements: rig.requirements,
            taskRunning: taskRunning,
          ),
        ),
      ),
    );

    await tester.pumpWidget(banner());
    expect(find.byKey(const ValueKey('engine-update-banner')), findsNothing);

    await tester.runAsync(() async {
      rig.release.bytes = utf8.encode('engine 2');
      await rig.requirements.checkEngineUpdate();
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('engine-update-banner')), findsOneWidget);
    expect(find.textContaining('new xcross engine with build fixes'),
        findsOneWidget);
    expect(find.text('Update engine'), findsOneWidget);

    await tester.runAsync(() async {
      rig.release.damaged = true;
      await rig.requirements.updateEngine();
    });
    await tester.pump();
    expect(find.textContaining('could not be updated'), findsOneWidget);
    expect(find.textContaining('keep building'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    await tester.runAsync(() async {
      rig.release.damaged = false;
      await rig.requirements.updateEngine();
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('engine-update-banner')), findsNothing);
  });
}
