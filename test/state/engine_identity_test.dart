// The app asks every engine who it is. An xcross it did not install (the
// original from GitHub, an old build) makes App Store builds without the icon,
// so the app does not build or upload with it, and says why.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/engine/engine_identity.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/state/devices.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/readiness.dart';
import 'package:xeasy_studio/src/state/requirements.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';

String _info({String engine = 'xcross-studio', int protocol = 1}) =>
    jsonEncode({
      'v': 1,
      'type': 'engine_info',
      'engine': engine,
      'protocol': protocol,
      'version': '2.0.9',
    });

/// How an engine answers `engine info --json`: [info] on stdout, or (null)
/// the usage error of an xcross without the command.
FakeLauncher _engine(String? info) => FakeLauncher(
  onStart: (process, arguments) async {
    final command = arguments.join(' ');
    if (command == '--version') process.out('xcross 2.0.9');
    if (command == XcrossCommands.engineInfo().join(' ')) {
      if (info == null) {
        process.err('Could not find a command named "engine".');
        await process.exit(64);
        return;
      }
      process.out(info);
    }
    await process.exit(0);
  },
);

({ReadinessController readiness, RequirementsController requirements}) _rig(
  FakeLauncher launcher,
) {
  final settings = Settings();
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => settings.effectiveInvocation,
  );
  final readiness = ReadinessController(jobs, settings);
  return (
    readiness: readiness,
    requirements: RequirementsController(
      readiness: readiness,
      devices: DeviceController(jobs, settings),
      settings: settings,
      jobs: jobs,
      windows: true,
    ),
  );
}

void main() {
  group('rules', () {
    test('only the app\'s engine at the minimum protocol is accepted', () {
      EngineIdentity? parse(String line) =>
          EngineIdentity.fromJson(jsonDecode(line) as Map<String, Object?>);
      expect(EngineIdentity.problemOf(parse(_info())), isNull);
      expect(
        EngineIdentity.problemOf(parse(_info(protocol: 7))),
        isNull,
        reason: 'newer engines are fine',
      );
      expect(
        EngineIdentity.problemOf(null),
        contains('original xcross from GitHub'),
      );
      expect(
        EngineIdentity.problemOf(parse(_info(engine: 'xcross'))),
        contains('not the engine this app needs'),
      );
      expect(
        EngineIdentity.problemOf(parse(_info(protocol: 0))),
        contains('too old'),
      );
      expect(parse('{"v":1,"type":"engine_info"}'), isNull);
    });

    test('builds and uploads need the app\'s engine; looking around does not',
        () {
      for (final command in [
        XcrossCommands.appStoreBuild(),
        XcrossCommands.build(mode: BuildMode.release),
        XcrossCommands.run(mode: BuildMode.debug),
        XcrossCommands.publish(),
        XcrossCommands.publish(ipa: 'app.ipa'),
        ['compose', 'build'],
      ]) {
        expect(EngineIdentity.needsSupportedEngine(command), isTrue,
            reason: command.join(' '));
      }
      for (final command in [
        XcrossCommands.version(),
        XcrossCommands.engineInfo(),
        XcrossCommands.doctor(),
        XcrossCommands.devices(),
        XcrossCommands.updateCheck(),
        XcrossCommands.install('app.ipa'),
      ]) {
        expect(EngineIdentity.needsSupportedEngine(command), isFalse,
            reason: command.join(' '));
      }
    });

    test('publish passes the checked IPA', () {
      expect(XcrossCommands.publish(), ['publish', '--wait', '--json']);
      expect(XcrossCommands.publish(ipa: 'C:/b/app.ipa'), [
        'publish',
        'C:/b/app.ipa',
        '--wait',
        '--json',
      ]);
    });
  });

  group('readiness and requirements', () {
    test('the app\'s engine: ready', () async {
      final rig = _rig(_engine(_info()));
      await rig.readiness.readVersion();
      expect(rig.readiness.engine?.engine, 'xcross-studio');
      expect(rig.readiness.engineProblem, isNull);
      expect(rig.requirements.row(RequirementId.engine).ready, isTrue);
    });

    test('the original xcross (no engine info): not ready, with why', () async {
      final rig = _rig(_engine(null));
      await rig.readiness.readVersion();
      expect(rig.readiness.cliVersion, 'xcross 2.0.9');
      expect(rig.readiness.engineProblem, contains('original xcross'));
      final row = rig.requirements.row(RequirementId.engine);
      expect(row.state, RequirementState.failed);
      expect(row.detail, contains('xcross 2.0.9'));
      expect(row.detail, contains('blank icon'));
    });

    test('an engine below the minimum protocol: too old', () async {
      final rig = _rig(_engine(_info(protocol: 0)));
      await rig.readiness.readVersion();
      expect(rig.readiness.engineProblem, contains('too old'));
      expect(
        rig.requirements.row(RequirementId.engine).state,
        RequirementState.failed,
      );
    });
  });

  test('the app refuses builds and uploads with such an engine', () async {
    final launcher = _engine(null);
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    final services = StudioServices(
      host: HostPlatform.current(),
      launcher: launcher,
      settings: Settings()..skipRequirementsAtLaunch = true,
      jobs: jobs,
      logs: LogSession(jobs, notifyEvery: Duration.zero),
      licence: LicenceController(
        config: LicenceConfig.parse(url: 'https://licence.example'),
        keyStore: MemoryKeyStore(),
        provider: FakeLicenceProvider(keys: const {}),
      ),
    );
    await services.readiness.readVersion();
    for (final command in [
      XcrossCommands.appStoreBuild(),
      XcrossCommands.publish(ipa: 'app.ipa'),
    ]) {
      final job = services.jobs.run('Refused', command);
      expect(await job.done, JobStatus.failed);
      expect(
        job.lines.map((l) => l.text).join('\n'),
        contains('original xcross from GitHub'),
      );
    }
    expect(
      launcher.starts.map((s) => s.arguments.join(' ')),
      isNot(anyElement(anyOf(startsWith('flutter build'), startsWith('publish')))),
    );
    // Looking around still works, so the user can see and fix it.
    expect(await services.jobs.run('Doctor', XcrossCommands.doctor()).done,
        JobStatus.succeeded);
  });
}
