// fixes (spec 045 replaced "Fix everything" with the tools list).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/engine/engine_installer.dart';
import 'package:xeasy_studio/src/engine/sha256.dart';
import 'package:xeasy_studio/src/state/devices.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/readiness.dart';
import 'package:xeasy_studio/src/state/requirements.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

String _check(String section, String name, String status, String message) =>
    jsonEncode({
      'v': 1,
      'type': 'check',
      'section': section,
      'name': name,
      'status': status,
      'message': message,
      'path': null,
    });

/// A doctor run for a PC with the tools missing (no Swift, no LLVM, no SDK).
List<String> _bare() => [
  _check('Flutter project', 'Flutter SDK', 'success', 'Found'),
  _check('iOS toolchain', 'swift', 'failure', 'Not found.'),
  _check('iOS toolchain', 'clang++', 'failure', 'Not found.'),
  _check(
    'iOS toolchain',
    'iOS clang',
    'failure',
    'Bad state: Darwin SDK is not installed.',
  ),
  _check('iOS toolchain', 'Darwin SDK', 'failure', 'Missing or incomplete.'),
  _check('iOS toolchain', 'AOT compiler (release)', 'success', 'Ready'),
  _check('Deployment', 'Device service', 'success', 'Reachable'),
];

List<String> _allGood() => [
  _check('Flutter project', 'Flutter SDK', 'success', 'Found'),
  _check('iOS toolchain', 'swift', 'success', 'Found'),
  _check('iOS toolchain', 'clang++', 'success', 'Found'),
  _check('iOS toolchain', 'iOS clang', 'success', 'Ready'),
  _check('iOS toolchain', 'Darwin SDK', 'success', 'Installed'),
  _check('iOS toolchain', 'AOT compiler (release)', 'success', 'Ready'),
  _check('Deployment', 'Authentication', 'success', 'Credentials are valid.'),
  _check('Deployment', 'Device service', 'success', 'Reachable'),
];

const _phone =
    '{"v":1,"type":"device","udid":"00008110-AAAA","name":"iPhone",'
    '"osVersion":"17.5","connection":"usb"}';

class _Rig {
  _Rig({
    List<String>? doctor,
    this.version = 'xcross 2.0.9',
    this.phone = false,
    bool windows = true,
    this.failCommand,
  }) {
    this.doctor = doctor ?? _bare();
    launcher = FakeLauncher(
      onStart: (process, arguments) async {
        final command = arguments.join(' ');
        final executable = launcher.starts.last.executable;
        if (broken.contains(executable)) {
          process.err('not found');
          await process.exit(1);
          return;
        }
        if (foreign.contains(executable) &&
            command == XcrossCommands.engineInfo().join(' ')) {
          process.err('Could not find a command named "engine".');
          await process.exit(64);
          return;
        }
        if (command == '--version') {
          if (version != null) {
            process.out(version!);
          } else {
            process.err('not found');
            await process.exit(1);
            return;
          }
        }
        if (command == XcrossCommands.engineInfo().join(' ')) {
          process.out(
            '{"v":1,"type":"engine_info","engine":"xcross-studio",'
            '"protocol":1,"version":"2.0.9"}',
          );
        }
        if (command == XcrossCommands.doctor().join(' ')) {
          this.doctor.forEach(process.out);
        }
        if (arguments.first == 'devices' && phone) process.out(_phone);
        if (failCommand != null && command.startsWith(failCommand!)) {
          await process.exit(1);
          return;
        }
        // A successful fix changes what the next doctor run reports.
        if (command.startsWith('setup') ||
            command.startsWith('flutter sdk auto')) {
          this.doctor =
              _bare()
                  .where(
                    (l) => !l.contains('"swift"') && !l.contains('clang++'),
                  )
                  .toList()
                ..addAll([
                  _check('iOS toolchain', 'swift', 'success', 'Found'),
                  _check('iOS toolchain', 'clang++', 'success', 'Found'),
                ]);
        }
        await process.exit(0);
      },
    );
    settings = Settings();
    jobs = JobCenter(
      launcher: launcher,
      invocation: () => settings.effectiveInvocation,
    );
    readiness = ReadinessController(jobs, settings);
    devices = DeviceController(jobs, settings);
    requirements = RequirementsController(
      readiness: readiness,
      devices: devices,
      settings: settings,
      jobs: jobs,
      windows: windows,
    );
  }

  final String? failCommand;
  late List<String> doctor;

  /// Executables that are the original xcross (no `engine info`).
  final Set<String> foreign = {};

  /// Executables that do not start.
  final Set<String> broken = {};
  String? version;
  bool phone;
  late final FakeLauncher launcher;
  late final Settings settings;
  late final JobCenter jobs;
  late final ReadinessController readiness;
  late final DeviceController devices;
  late final RequirementsController requirements;

  Future<void> check() async {
    await readiness.readVersion();
    await readiness.runDoctor().done;
    await devices.refresh();
  }

  List<String> get commands => [
    for (final s in launcher.starts) s.arguments.join(' '),
  ];
}

void main() {
  group('row states', () {
    test(
      'a bare PC: engine ready, tools and Flutter-independent rows missing',
      () async {
        final rig = _Rig();
        await rig.check();
        final r = rig.requirements;
        expect(r.row(RequirementId.engine).state, RequirementState.ready);
        expect(r.row(RequirementId.engine).detail, 'xcross 2.0.9');
        expect(r.row(RequirementId.hostTools).state, RequirementState.missing);
        expect(r.missingHostTools, [HostTool.swift, HostTool.llvm]);
        expect(r.row(RequirementId.flutterSdk).ready, isTrue);
        expect(r.row(RequirementId.teamKey).state, RequirementState.needsYou);
        expect(r.row(RequirementId.iphone).state, RequirementState.needsYou);
        expect(r.row(RequirementId.iphone).optional, isTrue);
        expect(r.row(RequirementId.project).optional, isTrue);
        expect(r.incomplete, isTrue);
        expect(r.allRequiredReady, isFalse);
      },
    );

    test(
      'a missing Xcode SDK is its own row; iOS clang does not turn LLVM red',
      () async {
        final rig = _Rig(
          doctor: [
            _check('iOS toolchain', 'swift', 'success', 'Found'),
            _check('iOS toolchain', 'clang++', 'success', 'Found'),
            _check(
              'iOS toolchain',
              'iOS clang',
              'failure',
              'Bad state: Darwin SDK is not installed.',
            ),
            _check(
              'iOS toolchain',
              'iOS linker',
              'failure',
              'Bad state: Darwin SDK is not installed.',
            ),
            _check(
              'iOS toolchain',
              'Darwin SDK',
              'failure',
              'Missing or incomplete.',
            ),
          ],
        );
        await rig.check();
        final r = rig.requirements;
        expect(
          r.missingHostTools,
          isEmpty,
          reason: 'LLVM is fine; the SDK is missing',
        );
        expect(r.row(RequirementId.hostTools).ready, isTrue);
        expect(r.row(RequirementId.xcodeSdk).state, RequirementState.needsYou);
        expect(r.row(RequirementId.xcodeSdk).detail, contains('Xcode.xip'));
      },
    );

    test(
      'no engine: the engine row is missing, with a way to say so',
      () async {
        final rig = _Rig(version: null);
        await rig.check();
        final row = rig.requirements.row(RequirementId.engine);
        expect(row.state, RequirementState.missing);
        expect(row.detail, 'xcross is not installed.');
      },
    );

    test('everything ready, with an iPhone: all required rows ready', () async {
      final rig = _Rig(doctor: _allGood(), phone: true);
      await rig.check();
      final r = rig.requirements;
      expect(
        r.allRequiredReady,
        isTrue,
        reason: r.rows.map((x) => '${x.id.name}:${x.state.name}').join(' '),
      );
      expect(r.incomplete, isFalse);
      expect(r.readyCount, r.totalRequired);
      expect(r.row(RequirementId.iphone).detail, 'Found iPhone.');
    });

    test('everything ready without an iPhone: setup is complete (owner '
        '2026-11-12: the iPhone is optional)', () async {
      final rig = _Rig(doctor: _allGood());
      await rig.check();
      final r = rig.requirements;
      expect(r.row(RequirementId.iphone).state, RequirementState.needsYou);
      expect(r.row(RequirementId.iphone).optional, isTrue);
      expect(
        r.allRequiredReady,
        isTrue,
        reason: r.rows.map((x) => '${x.id.name}:${x.state.name}').join(' '),
      );
      expect(r.incomplete, isFalse);
      expect(r.readyCount, r.totalRequired);
    });
  });

  group('fixes', () {
    test(
      'Windows installs one host tool per job with XCROSS_SETUP_ONLY',
      () async {
        final rig = _Rig();
        await rig.check();
        expect(await rig.requirements.installHostTool(HostTool.swift), isTrue);
        final start = rig.launcher.starts.firstWhere(
          (s) => s.arguments.join(' ').startsWith('setup'),
        );
        expect(start.arguments.join(' '), 'setup --yes --manager direct');
        expect(start.environment['XCROSS_SETUP_ONLY'], 'swift');
      },
    );

    test(
      'Linux runs setup --yes (the whole set) with no tool variable',
      () async {
        final rig = _Rig(windows: false);
        await rig.check();
        await rig.requirements.installHostTool(HostTool.swift);
        final start = rig.launcher.starts.firstWhere(
          (s) => s.arguments.join(' ').startsWith('setup'),
        );
        expect(start.arguments.join(' '), 'setup --yes');
        expect(start.environment.containsKey('XCROSS_SETUP_ONLY'), isFalse);
      },
    );

    test('Xcode SDK: install and remove run the xcross commands', () async {
      final rig = _Rig();
      await rig.check();
      await rig.requirements.installXcodeSdk(r'C:\dl\Xcode.xip');
      await rig.requirements.removeXcodeSdk();
      expect(
        rig.commands,
        containsAllInOrder([r'sdk install C:\dl\Xcode.xip', 'sdk clean']),
      );
    });

    test('a failed host tool install says so and the tool stays missing', () async {
      final rig = _Rig(failCommand: 'setup');
      await rig.check();
      expect(await rig.requirements.installHostTool(HostTool.swift), isFalse);
      expect(rig.requirements.missingHostTools, contains(HostTool.swift));
    });
  });

  group('the doctor re-runs when the world changes (037-C)', () {
    int doctors(_Rig rig) => rig.commands
        .where((c) => c == XcrossCommands.doctor().join(' '))
        .length;

    test('a new project folder re-runs it', () async {
      final rig = _Rig();
      await rig.check();
      final before = doctors(rig);
      await rig.settings.update((s) => s.projectPath = r'C:pps\demo');
      await rig.readiness.doctor!.done;
      expect(doctors(rig), before + 1);
      expect(rig.requirements.rechecksFromChanges, 1);
      // Clearing it is a change too.
      await rig.settings.update((s) => s.projectPath = null);
      await rig.readiness.doctor!.done;
      expect(doctors(rig), before + 2);
    });

    test(
      'plugging an iPhone in or out re-runs it; the first listing does not',
      () async {
        final rig = _Rig();
        await rig.check(); // first listing: no phone, the baseline
        expect(
          rig.requirements.rechecksFromChanges,
          0,
          reason: 'a baseline, not a change',
        );
        final before = doctors(rig);
        rig.phone = true;
        await rig.devices.refresh();
        await rig.readiness.doctor!.done;
        expect(doctors(rig), before + 1, reason: 'plugged in');
        rig.phone = false;
        await rig.devices.refresh();
        await rig.readiness.doctor!.done;
        expect(doctors(rig), before + 2, reason: 'unplugged');
        await rig.devices.refresh(); // nothing changed
        expect(doctors(rig), before + 2);
      },
    );

    test(
      'a phone already there at the first listing is not a change',
      () async {
        final rig = _Rig(phone: true);
        await rig.check();
        expect(rig.requirements.rechecksFromChanges, 0);
      },
    );

    test(
      'changes while the doctor is running queue one more run, not a pile',
      () async {
        final rig = _Rig();
        await rig.check();
        final before = doctors(rig);
        final running = rig.readiness.runDoctor();
        await rig.settings.update((s) => s.projectPath = r'C:');
        await rig.settings.update((s) => s.projectPath = r'C:');
        await running.done;
        await rig.readiness.doctor!.done;
        // the running one, plus exactly one queued rerun
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(doctors(rig), before + 2);
      },
    );
  });

  group('the xcross engine row', () {
    late Directory config;
    setUp(() => config = Directory.systemTemp.createTempSync('studio-req-'));
    tearDown(() => config.deleteSync(recursive: true));

    test('installing sets the managed engine as the one jobs run', () async {
      final rig = _Rig(version: null);
      final bytes = utf8.encode('zip');
      final fetcher = _FakeFetcher(Sha256.hex(bytes), bytes);
      final installer = EngineInstaller(
        fetcher: fetcher,
        launcher: FakeLauncher(
          onStart: (process, arguments) async {
            final into = arguments[arguments.indexOf('-C') + 1];
            File(p.join(into, 'bin', 'xcross.exe'))
              ..createSync(recursive: true)
              ..writeAsStringSync('x');
            await process.exit(0);
          },
        ),
        configDirectory: config.path,
        asset: 'xcross-windows-x64.zip',
        windows: true,
      );
      final requirements = RequirementsController(
        readiness: rig.readiness,
        devices: rig.devices,
        settings: rig.settings,
        jobs: rig.jobs,
        engine: installer,
        windows: true,
      );
      await rig.readiness.readVersion();
      expect(
        requirements.row(RequirementId.engine).state,
        RequirementState.missing,
      );
      rig.version = 'xcross 2.0.9'; // what the installed engine will report
      expect(await requirements.installEngine(), isTrue);
      expect(rig.settings.managedXcross, installer.executable);
      expect(rig.settings.effectiveInvocation.executable, installer.executable);
      expect(requirements.row(RequirementId.engine).ready, isTrue);
      await requirements.removeEngine();
      expect(rig.settings.managedXcross, isNull);
      expect(installer.executable, isNull);
    });

    test('a failed install keeps the reason on the row', () async {
      final rig = _Rig(version: null);
      final bytes = utf8.encode('zip');
      final installer = EngineInstaller(
        fetcher: _FakeFetcher('0' * 64, bytes),
        launcher: FakeLauncher(onStart: (p, a) async => p.exit(0)),
        configDirectory: config.path,
        asset: 'xcross-windows-x64.zip',
        windows: true,
      );
      final requirements = RequirementsController(
        readiness: rig.readiness,
        devices: rig.devices,
        settings: rig.settings,
        jobs: rig.jobs,
        engine: installer,
        windows: true,
      );
      await rig.readiness.readVersion();
      expect(await requirements.installEngine(), isFalse);
      final row = requirements.row(RequirementId.engine);
      expect(row.state, RequirementState.failed);
      expect(row.detail, contains('does not match its SHA-256'));
    });

    const chosen = r'C:\tools\xcross\bin\xcross.exe';

    test('a chosen xcross file is the one jobs run, and is checked', () async {
      final rig = _Rig()..foreign.add(chosen);
      await rig.check();
      expect(rig.requirements.row(RequirementId.engine).ready, isTrue);

      await rig.requirements.useEngineAt(chosen);
      expect(rig.settings.invocation.executable, chosen);
      expect(rig.requirements.chosenEngine, chosen);
      expect(
        rig.launcher.starts.last.executable,
        chosen,
        reason: 'the engine is asked who it is',
      );
      final row = rig.requirements.row(RequirementId.engine);
      expect(row.state, RequirementState.failed);
      expect(row.detail, contains('not the engine this app needs'));

      // Clearing the field goes back to the app's own engine.
      await rig.requirements.useEngineAt(null);
      expect(rig.settings.invocation.isDefault, isTrue);
      expect(rig.requirements.chosenEngine, isNull);
      expect(rig.requirements.row(RequirementId.engine).ready, isTrue);
    });

    test('a chosen file that does not start says so on the row', () async {
      final rig = _Rig()..broken.add(chosen);
      await rig.check();
      await rig.requirements.useEngineAt('  $chosen  ');
      expect(rig.settings.invocation.executable, chosen, reason: 'trimmed');
      final row = rig.requirements.row(RequirementId.engine);
      expect(row.state, RequirementState.failed);
      expect(row.detail, contains('could not be started from $chosen'));
    });

    test('a read of the previous engine never overwrites the chosen one', () async {
      final rig = _Rig()..foreign.add('xcross');
      final previous = rig.readiness.readVersion();
      final choice = rig.requirements.useEngineAt(chosen);
      await Future.wait([previous, choice]);
      expect(rig.readiness.engineProblem, isNull);
      expect(rig.requirements.row(RequirementId.engine).ready, isTrue);
    });
  });
}

class _FakeFetcher implements ReleaseFetcher {
  _FakeFetcher(this.hash, this.bytes);
  final String hash;
  final List<int> bytes;

  @override
  Future<String> getText(Uri uri) async => '$hash  xcross-windows-x64.zip\n';

  @override
  Future<Uri?> redirectOf(Uri uri) async => null;

  @override
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  }) async => destination.writeAsBytesSync(bytes);
}
