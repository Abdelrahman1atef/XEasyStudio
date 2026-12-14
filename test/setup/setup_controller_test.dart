// install in, one administrator prompt, checks before anything runs, and
// what happens when a step fails or the user stops.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/setup/setup_controller.dart';
import 'package:xeasy_studio/src/setup/setup_tools.dart';
import 'package:xeasy_studio/src/state/devices.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/readiness.dart';
import 'package:xeasy_studio/src/state/requirements.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/toolchain/toolchain_lock.dart';

import '../support/fake_launcher.dart';
import '../ui/app_test.dart' show check;
import 'setup_fakes.dart';

class _Rig {
  _Rig({
    Map<SetupToolId, ToolFinding>? found,
    this.flutterFails = false,
    Map<String, int> exitCodes = const {},
    bool declineElevation = false,
    String signatureStatus = 'Valid',
    FakeDownloader? downloader,
    this.pipCode = 0,
    Map<String, String> environment = const {'ProgramFiles': r'C:\Program Files'},
    void Function(String tool, List<String> arguments)? onInstall,
  }) {
    launcher = FakeLauncher(
      onStart: (process, arguments) async {
        final command = arguments.join(' ');
        if (command == '--version') process.out('xcross 2.0.9-xs.4');
        if (command == XcrossCommands.engineInfo().join(' ')) {
          process.out(
            '{"v":1,"type":"engine_info","engine":"xcross-studio",'
            '"protocol":1,"version":"2.0.9"}',
          );
        }
        if (command == XcrossCommands.doctor().join(' ')) {
          process
            ..out(check('Flutter project', 'Flutter SDK', 'failure', 'None.'))
            ..out(check('iOS toolchain', 'swift', 'failure', 'Not found.'));
        }
        final fail = flutterFails && command.startsWith('flutter sdk install');
        if (fail) process.out('{"v":1,"type":"error","message":"no network"}');
        await process.exit(fail ? 1 : 0);
      },
    );
    jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    settings = Settings();
    readiness = ReadinessController(jobs, settings);
    requirements = RequirementsController(
      readiness: readiness,
      devices: DeviceController(jobs, settings),
      settings: settings,
      jobs: jobs,
      windows: true,
    );
    probe = FakeProbe({
      SetupToolId.vs: const ToolFinding.missing(),
      SetupToolId.llvm: const ToolFinding.missing(),
      SetupToolId.swift: const ToolFinding.missing(),
      SetupToolId.python: const ToolFinding.missing(),
      SetupToolId.pymobiledevice3: const ToolFinding.missing(),
      SetupToolId.git: const ToolFinding.found(
        path: r'C:\Program Files\Git\cmd\git.exe',
      ),
      ...?found,
    });
    runner = FakeInstallerRunner(
      probe: probe,
      exitCodes: exitCodes,
      declineElevation: declineElevation,
      signatureStatus: signatureStatus,
      onInstall: onInstall,
    );
    work = Directory.systemTemp.createTempSync('studio-setup-');
    browser = Directory.systemTemp.createTempSync('studio-browser-');
    this.downloader = downloader ?? FakeDownloader();
    setup = SetupController(
      requirements: requirements,
      jobs: jobs,
      workDirectory: work.path,
      environment: environment,
      lock: testLock(),
      probe: probe,
      runner: runner,
      downloader: this.downloader,
      browserDownloads: () async => browser.path,
      command: (exe, arguments) async {
        pip.add([exe, ...arguments]);
        if (arguments.contains('install')) {
          if (pipCode == 0) {
            probe.results[SetupToolId.pymobiledevice3] =
                const ToolFinding.found(version: 'new');
          }
          return (pipCode, 'Successfully installed pymobiledevice3');
        }
        return (0, r'C:\Users\me\AppData\Roaming\Python\Python314\Scripts');
      },
      windows: true,
    );
  }

  final bool flutterFails;
  final int pipCode;
  late final FakeLauncher launcher;
  late final JobCenter jobs;
  late final Settings settings;
  late final ReadinessController readiness;
  late final RequirementsController requirements;
  late final FakeProbe probe;
  late final FakeInstallerRunner runner;
  late final FakeDownloader downloader;
  late final Directory work;

  /// Stands in for the user's Downloads folder.
  late final Directory browser;
  late final SetupController setup;
  final List<List<String>> pip = [];

  List<String> get commands => [
    for (final s in launcher.starts) s.arguments.join(' '),
  ];

  /// The engine is there and its checks ran (Flutter missing).
  Future<void> engineChecked() async {
    await readiness.readVersion();
    await readiness.runDoctor().done;
  }

  void dispose() {
    work.deleteSync(recursive: true);
    browser.deleteSync(recursive: true);
  }
}

void main() {
  final lock = ToolchainLock.current;

  test(
    'the lock has a checked Windows download for every tool Studio installs',
    () {
      for (final id in ['vs', 'swift', 'llvm', 'python', 'git']) {
        final pin = lock.pin(id)!;
        for (final arm64 in [false, true]) {
          final download = pin.download(arm64: arm64);
          expect(download, isNotNull, reason: '$id arm64=$arm64');
          expect(download!.url, startsWith('https://'), reason: id);
          expect(
            download.verifiable,
            isTrue,
            reason: '$id needs sha256 or signer',
          );
        }
        expect(pin.method, isNotNull, reason: id);
      }
      expect(lock.pin('vs')!.admin, isTrue);
      expect(lock.pin('llvm')!.admin, isTrue);
      expect(lock.pin('git')!.admin, isTrue);
      expect(lock.pin('git')!.download(arm64: false)!.sha256, isNotNull);
      expect(lock.pin('swift')!.admin, isFalse);
      expect(
        lock.pin('python')!.argumentsFor(arm64: false),
        contains('InstallAllUsers=0'),
      );
      expect(
        lock.pin('vs')!.argumentsFor(arm64: true),
        contains('Microsoft.VisualStudio.Component.VC.Tools.ARM64'),
      );
    },
  );

  test(
    'what is missing is ticked; another version and what is there are not',
    () async {
      final rig = _Rig(
        found: {
          SetupToolId.swift: const ToolFinding.found(version: '6.9.0'),
          SetupToolId.python: ToolFinding.found(
            version: lock.versionOf('python'),
          ),
        },
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.status(SetupToolId.swift).phase, ToolPhase.different);
      expect(rig.setup.status(SetupToolId.python).phase, ToolPhase.installed);
      expect(rig.setup.selected, {
        SetupToolId.vs,
        SetupToolId.llvm,
        SetupToolId.pymobiledevice3,
        SetupToolId.flutter,
      });
      expect(rig.setup.freeBytes, isNotNull);
    },
  );

  test('one Install: admin installers behind one prompt, the rest one by one, then the doctor', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final result = await rig.setup.installSelected();
    expect(rig.runner.elevatedRuns, [
      ['vs', 'llvm'],
    ]);
    // In the order their downloads finish, which varies.
    expect(
      rig.runner.runs.map(FakeInstallerRunner.toolOf),
      unorderedEquals(['python', 'swift']),
    );
    final version = lock.versionOf('pymobiledevice3');
    expect(
      rig.pip.first,
      containsAllInOrder(['-m', 'pip', 'install', '--user']),
    );
    expect(rig.pip.first.last, 'pymobiledevice3==$version');
    final flutter = lock.versionOf('flutter');
    expect(
      rig.commands,
      containsAllInOrder([
        'flutter sdk install $flutter',
        'flutter sdk use $flutter',
      ]),
    );
    expect(result.failed, isEmpty);
    expect(
      result.installed,
      containsAll([
        SetupToolId.vs,
        SetupToolId.llvm,
        SetupToolId.swift,
        SetupToolId.python,
        SetupToolId.pymobiledevice3,
        SetupToolId.flutter,
      ]),
    );
    // LLVM's and pip's folders go on the user's PATH for terminals.
    expect(
      rig.runner.addedToPath.any((d) => d.endsWith(p.join('LLVM', 'bin'))),
      isTrue,
    );
    expect(rig.runner.addedToPath.any((d) => d.endsWith('Scripts')), isTrue);
    // The doctor ran again at the end.
    expect(
      rig.commands.where((c) => c == 'flutter doctor').length,
      greaterThanOrEqualTo(2),
    );
    // Installed files are deleted.
    expect(
      rig.work
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.exe') || f.path.endsWith('.msi')),
      isEmpty,
    );
  });

  test(
    'a failed download fails that row only; the others still install',
    () async {
      final rig = _Rig(
        downloader: FakeDownloader(fail: {'swift-6.4.2-RELEASE-windows10.exe'}),
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      expect(result.failed, [SetupToolId.swift]);
      expect(rig.setup.status(SetupToolId.swift).phase, ToolPhase.failed);
      expect(rig.setup.status(SetupToolId.swift).detail, contains('HTTP 404'));
      expect(
        rig.setup.logOf(SetupToolId.swift).join('\n'),
        contains('download.swift.org'),
      );
      expect(result.installed, contains(SetupToolId.python));
      // Retry installs just that one.
      expect(rig.setup.selected, contains(SetupToolId.swift));
    },
  );

  test(
    'a declined Windows prompt fails the admin tools and says what to do',
    () async {
      final rig = _Rig(declineElevation: true);
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      expect(result.failed, containsAll([SetupToolId.vs, SetupToolId.llvm]));
      expect(rig.setup.status(SetupToolId.vs).detail, contains('choose Yes'));
      expect(result.installed, contains(SetupToolId.swift));
    },
  );

  test(
    'a file without a valid publisher signature is deleted and never run',
    () async {
      final rig = _Rig(signatureStatus: 'NotSigned');
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      // Python and Swift are checked by signature (their makers publish no
      // SHA-256 in the lock); the test lock gives every file a SHA-256 too, so
      // the signature decides.
      expect(
        result.failed,
        containsAll([SetupToolId.swift, SetupToolId.python]),
      );
      expect(rig.runner.runs, isEmpty);
      expect(
        rig.setup.status(SetupToolId.swift).detail,
        contains('did not pass its check'),
      );
    },
  );

  test('an installer error code fails the row with that code; a restart code passes', () async {
    final rig = _Rig(exitCodes: {'swift': 1603, 'vs': 3010});
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final result = await rig.setup.installSelected();
    expect(result.failed, contains(SetupToolId.swift));
    expect(rig.setup.status(SetupToolId.swift).detail, contains('1603'));
    expect(result.installed, contains(SetupToolId.vs));
    expect(result.restartNeeded, isTrue);
  });

  test('a full disk (HRESULT 0x80070070) says to free space; other codes show their hex', () async {
    final rig = _Rig(exitCodes: {'vs': -2147024784, 'swift': -2147024891});
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final result = await rig.setup.installSelected();
    expect(result.failed, containsAll([SetupToolId.vs, SetupToolId.swift]));
    final vs = rig.setup.status(SetupToolId.vs).detail!;
    expect(vs, contains('The disk is full'));
    expect(vs, contains('Free up space on drive'));
    expect(vs, contains('about 4 GB'));
    expect(
      rig.setup.status(SetupToolId.swift).detail,
      contains('(0x80070005)'),
    );
  });

  test(
    'pymobiledevice3 waits for Python and is skipped when Python fails',
    () async {
      final rig = _Rig(exitCodes: {'python': 1603});
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      expect(
        result.failed,
        containsAll([SetupToolId.python, SetupToolId.pymobiledevice3]),
      );
      expect(rig.pip, isEmpty);
      expect(
        rig.setup.status(SetupToolId.pymobiledevice3).detail,
        contains('Needs Python'),
      );
    },
  );

  test('a pip failure fails pymobiledevice3 with its exit code', () async {
    final rig = _Rig(pipCode: 1);
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final result = await rig.setup.installSelected();
    expect(result.failed, contains(SetupToolId.pymobiledevice3));
    expect(
      rig.setup.status(SetupToolId.pymobiledevice3).detail,
      contains('exit code 1'),
    );
    expect(result.installed, contains(SetupToolId.python));
  });

  test('Stop: no installer runs and the rows say stopped', () async {
    final hold = Completer<void>();
    final rig = _Rig(downloader: FakeDownloader(hold: hold.future));
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final run = rig.setup.installSelected();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(rig.setup.running, isTrue);
    rig.setup.cancel();
    hold.complete();
    final result = await run;
    expect(result.cancelled, isTrue);
    expect(rig.runner.runs, isEmpty);
    expect(rig.runner.elevatedRuns, isEmpty);
    expect(rig.setup.running, isFalse);
  });

  test(
    'a failed Flutter install says why; Install another version is per row',
    () async {
      final rig = _Rig(
        flutterFails: true,
        found: {
          SetupToolId.vs: const ToolFinding.found(version: '17.14'),
          SetupToolId.llvm: const ToolFinding.found(version: '21.1.0'),
          SetupToolId.swift: const ToolFinding.found(version: '6.4.0'),
          SetupToolId.python: const ToolFinding.found(version: '3.13.1'),
          SetupToolId.pymobiledevice3: const ToolFinding.found(
            version: '9.0.0',
          ),
        },
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.selected, {SetupToolId.flutter});
      final result = await rig.setup.installSelected();
      expect(result.failed, [SetupToolId.flutter]);
      expect(rig.setup.status(SetupToolId.flutter).phase, ToolPhase.failed);
      // LLVM 21 works: it is offered as "Install <tested>", not ticked.
      expect(rig.setup.status(SetupToolId.llvm).phase, ToolPhase.different);
      expect(rig.setup.selectable(SetupToolId.llvm), isTrue);
      final one = await rig.setup.installOne(SetupToolId.llvm);
      expect(one.installed, [SetupToolId.llvm]);
      expect(rig.runner.elevatedRuns, [
        ['llvm'],
      ]);
    },
  );

  test(
    'without an engine Flutter waits for it and is not installable alone',
    () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      rig.readiness.markNoEngine();
      await rig.setup.refresh();
      expect(
        rig.setup.status(SetupToolId.flutter).detail,
        'Installed after the engine.',
      );
      expect(
        rig.requirements.row(RequirementId.hostTools).state,
        RequirementState.missing,
      );
      expect(
        rig.requirements.row(RequirementId.flutterSdk).detail,
        'Installed after the engine.',
      );
      // No engine installer in this rig: the engine row cannot be ticked, and
      // Flutter fails with the reason when installed alone.
      final result = await rig.setup.installOne(SetupToolId.flutter);
      expect(result.failed, [SetupToolId.flutter]);
      expect(
        rig.setup.status(SetupToolId.flutter).detail,
        contains('Needs the engine'),
      );
    },
  );

  group('Git for Flutter', () {
    test('AC-045-GIT missing Git is ticked, installs behind the one prompt, '
        'and Flutter installs after it', () async {
      final rig = _Rig(found: {SetupToolId.git: const ToolFinding.missing()});
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.selected, contains(SetupToolId.git));
      final result = await rig.setup.installSelected();
      expect(rig.runner.elevatedRuns, [
        ['vs', 'llvm', 'git'],
      ]);
      expect(result.installed, containsAll([SetupToolId.git, SetupToolId.flutter]));
      expect(
        rig.commands,
        contains('flutter sdk install ${lock.versionOf('flutter')}'),
      );
    });

    test('AC-045-GIT ticking Flutter ticks Git when Git is missing', () async {
      final rig = _Rig(found: {SetupToolId.git: const ToolFinding.missing()});
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      rig.setup
        ..toggle(SetupToolId.git, false)
        ..toggle(SetupToolId.flutter, false);
      expect(rig.setup.selected, isNot(contains(SetupToolId.git)));
      rig.setup.toggle(SetupToolId.flutter, true);
      expect(rig.setup.selected, contains(SetupToolId.git));
    });

    test('AC-045-GIT a failed Git install stops Flutter before it starts',
        () async {
      final rig = _Rig(
        found: {SetupToolId.git: const ToolFinding.missing()},
        exitCodes: {'git': 4},
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      expect(result.failed, containsAll([SetupToolId.git, SetupToolId.flutter]));
      expect(
        rig.setup.status(SetupToolId.flutter).detail,
        contains('Needs Git'),
      );
      expect(
        rig.commands.where((c) => c.startsWith('flutter sdk install')),
        isEmpty,
      );
    });
  });

  group("the installers' own logs", () {
    test('AC-045-LOG an LLVM 1603 shows Windows Installer\'s error and keeps '
        'its lines for the report', () async {
      final rig = _Rig(
        exitCodes: {'llvm': 1603},
        onInstall: (tool, arguments) {
          if (tool != 'llvm') return;
          final at = arguments.indexOf('/l*v');
          expect(at, greaterThanOrEqualTo(0), reason: 'msiexec writes a log');
          // msiexec writes UTF-16 LE with a BOM.
          const text =
              'MSI (s) (A4:B8) [10:00:00:001]: Doing action: InstallFiles\r\n'
              'MSI (s) (A4:B8) [10:00:01:002]: Product: LLVM -- Error 1310. '
              r'Error writing to file: C:\Program Files\LLVM\bin\clang.exe.'
              '\r\n'
              'Action ended 10:00:02: InstallFinalize. Return value 3.\r\n';
          File(arguments[at + 1])
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync([
              0xFF,
              0xFE,
              for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
            ]);
        },
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      final result = await rig.setup.installSelected();
      expect(result.failed, contains(SetupToolId.llvm));
      final detail = rig.setup.status(SetupToolId.llvm).detail!;
      expect(detail, contains('code 1603'));
      expect(
        detail,
        contains(
          r'Windows Installer said: "Error 1310. Error writing to file: '
          r'C:\Program Files\LLVM\bin\clang.exe."',
        ),
      );
      final log = rig.setup.logOf(SetupToolId.llvm).join('\n');
      expect(log, contains('Return value 3.'));
      expect(log, contains('Full log:'));
    });

    test('AC-045-LOG a Visual Studio failure reads its dd_ logs in TEMP',
        () async {
      final temp = Directory.systemTemp.createTempSync('studio-vs-temp-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final rig = _Rig(
        exitCodes: {'vs': 5002},
        environment: {
          'ProgramFiles': r'C:\Program Files',
          'TEMP': temp.path,
        },
        onInstall: (tool, arguments) {
          if (tool != 'vs') return;
          File(p.join(temp.path, 'dd_setup_20261120_errors.log'))
              .writeAsStringSync(
                'Package Microsoft.VisualStudio.Setup.Configuration failed '
                'to install: 0x80070643\n',
              );
          File(p.join(temp.path, 'dd_bootstrapper_20261120.log'))
              .writeAsStringSync('Info: started\nError: setup engine exited\n');
        },
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      await rig.setup.installSelected();
      final detail = rig.setup.status(SetupToolId.vs).detail!;
      expect(detail, contains('code 5002'));
      expect(detail, contains('failed to install: 0x80070643'));
      final log = rig.setup.logOf(SetupToolId.vs).join('\n');
      expect(log, contains('dd_bootstrapper_20261120.log: Error: setup engine'));
    });

    test('AC-045-LOG known Visual Studio codes get their own words', () async {
      final rig = _Rig(exitCodes: {'vs': 8006});
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      await rig.setup.installSelected();
      expect(
        rig.setup.status(SetupToolId.vs).detail,
        contains('Visual Studio Installer is already open'),
      );
    });
  });

  group('Already installed? Choose where', () {
    /// A Flutter SDK folder with its launchers, in a temp folder.
    Directory flutterSdk() {
      final parent = Directory.systemTemp.createTempSync('studio-own-flutter-');
      addTearDown(() => parent.deleteSync(recursive: true));
      final root = Directory(p.join(parent.path, 'flutter'));
      for (final name in ['flutter', 'flutter.bat']) {
        File(p.join(root.path, 'bin', name))
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
      }
      return root;
    }

    test('AC-045-PATH the SDK is found from its bin, itself, or the folder '
        'around it', () {
      final root = flutterSdk().path;
      String? of(String folder) =>
          SetupController.flutterRootOf(folder, windows: true);
      expect(of(p.join(root, 'bin')), root);
      expect(of('${p.join(root, 'bin')}${p.separator}'), root);
      expect(of(root), root);
      expect(of(p.dirname(root)), p.join(p.dirname(root), 'flutter'));
      expect(of(p.join(root, 'packages')), isNull);
      File(p.join(root, 'bin', 'flutter.bat')).deleteSync();
      expect(of(root), isNull, reason: 'Windows needs flutter.bat');
      expect(SetupController.flutterRootOf(root, windows: false), root);
    });

    test('AC-045-PATH choosing the Flutter bin folder makes iOS builds use '
        'that SDK', () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.canChoosePath(SetupToolId.flutter), isTrue);
      final root = flutterSdk().path;
      final error = await rig.setup.useChosenPath(
        SetupToolId.flutter,
        p.join(root, 'bin'),
      );
      expect(error, isNull);
      expect(rig.commands, contains('flutter sdk use $root'));
      expect(
        rig.setup.logOf(SetupToolId.flutter).join('\n'),
        contains('iOS builds use the Flutter SDK in $root'),
      );
    });

    test('AC-045-PATH a folder that is not a Flutter SDK says what to choose '
        'and runs nothing', () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      await rig.engineChecked();
      final before = rig.commands.length;
      final error = await rig.setup.useChosenPath(
        SetupToolId.flutter,
        rig.work.path,
      );
      expect(error, contains('bin folder inside your Flutter SDK'));
      expect(rig.commands.length, before);
      expect(
        await rig.setup.useChosenPath(SetupToolId.swift, r'relative\bin'),
        contains('Browse'),
      );
    });

    test('AC-045-PATH another copy of a found tool: a copy still found first '
        'is named; the chosen one found is fine', () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.canChoosePath(SetupToolId.git), isFalse);
      expect(rig.setup.pathSupported(SetupToolId.git), isTrue);
      final cmd = Directory(p.join(rig.browser.path, 'PortableGit', 'cmd'))
        ..createSync(recursive: true);
      File(p.join(cmd.path, 'git.exe')).writeAsStringSync('');
      final shadowed = await rig.setup.useChosenPath(
        SetupToolId.git,
        p.join(rig.browser.path, 'PortableGit'),
      );
      expect(rig.runner.addedToPath, [cmd.path]);
      expect(
        shadowed,
        contains(r'still finds git.exe in C:\Program Files\Git\cmd first'),
      );
      rig.probe.results[SetupToolId.git] = ToolFinding.found(
        path: p.join(cmd.path, 'git.exe'),
      );
      expect(await rig.setup.useChosenPath(SetupToolId.git, cmd.path), isNull);
    });

    test('AC-045-PATH only missing tools Studio can point at offer the field',
        () async {
      final rig = _Rig(
        found: {
          SetupToolId.python: ToolFinding.found(
            version: lock.versionOf('python'),
          ),
        },
      );
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      expect(rig.setup.canChoosePath(SetupToolId.swift), isTrue);
      expect(rig.setup.canChoosePath(SetupToolId.llvm), isTrue);
      expect(rig.setup.canChoosePath(SetupToolId.python), isFalse,
          reason: 'installed');
      expect(rig.setup.canChoosePath(SetupToolId.git), isFalse,
          reason: 'installed');
      expect(rig.setup.canChoosePath(SetupToolId.vs), isFalse,
          reason: 'found through Visual Studio Installer, not a folder');
      expect(rig.setup.canChoosePath(SetupToolId.pymobiledevice3), isFalse);
    });
  });

  test('Download it myself: the file in Downloads is checked, installed and kept; nothing downloads', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    final name = rig.setup.downloadFileName(SetupToolId.swift)!;
    expect(name, 'swift-6.4.2-RELEASE-windows10.exe');
    // The browser renamed it because an older copy was there.
    final saved = File(
      p.join(rig.browser.path, 'swift-6.4.2-RELEASE-windows10 (1).exe'),
    )..writeAsBytesSync(fakeInstallerBytes);
    rig.setup.setManual(SetupToolId.swift, true);
    await rig.setup.lookForFiles();
    expect(rig.setup.localInstaller(SetupToolId.swift)?.path, saved.path);
    final result = await rig.setup.installSelected();
    expect(result.installed, contains(SetupToolId.swift));
    expect(
      rig.downloader.fetched.map((u) => u.host),
      isNot(contains('download.swift.org')),
    );
    expect(rig.runner.runs.map((f) => f.path), contains(saved.path));
    expect(
      saved.existsSync(),
      isTrue,
      reason: "the user's own file is not deleted",
    );
    expect(
      rig.setup.logOf(SetupToolId.swift).join('\n'),
      contains('Using the file you downloaded'),
    );
  });

  test('Download it myself without the file: that row says so, nothing downloads, the rest installs', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    rig.setup.setManual(SetupToolId.llvm, true);
    final result = await rig.setup.installSelected();
    expect(result.failed, [SetupToolId.llvm]);
    expect(
      rig.setup.status(SetupToolId.llvm).detail,
      contains('not there yet'),
    );
    expect(
      rig.downloader.fetched.map((u) => u.host),
      isNot(contains('github.com')),
    );
    expect(rig.runner.elevatedRuns, [
      ['vs'],
    ]);
    expect(result.installed, contains(SetupToolId.swift));
  });

  test("a file put in Studio's folder is found and used; a bad one in Downloads is not run", () async {
    final rig = _Rig(signatureStatus: 'NotSigned');
    addTearDown(rig.dispose);
    await rig.engineChecked();
    await rig.setup.refresh();
    // LLVM is checked by SHA-256: the right bytes in Studio's folder pass.
    final llvmName = rig.setup.downloadFileName(SetupToolId.llvm)!;
    final llvm = File(
      p.join(rig.setup.prepareDownloadFolder(SetupToolId.llvm), llvmName),
    )..writeAsBytesSync(fakeInstallerBytes);
    // Swift is checked by Apple's signature, which this file does not have.
    final swift = File(
      p.join(rig.browser.path, rig.setup.downloadFileName(SetupToolId.swift)!),
    )..writeAsBytesSync(fakeInstallerBytes);
    rig.setup
      ..setManual(SetupToolId.llvm, true)
      ..setManual(SetupToolId.swift, true);
    await rig.setup.lookForFiles();
    expect(rig.setup.localInstaller(SetupToolId.llvm)?.path, llvm.path);
    final result = await rig.setup.installSelected();
    expect(result.installed, contains(SetupToolId.llvm));
    expect(result.failed, contains(SetupToolId.swift));
    expect(
      rig.setup.status(SetupToolId.swift).detail,
      contains('did not pass its check'),
    );
    expect(rig.runner.runs.map((f) => f.path), isNot(contains(swift.path)));
    expect(swift.existsSync(), isTrue);
    expect(
      rig.downloader.fetched.map((u) => u.host),
      isNot(anyOf(contains('github.com'), contains('download.swift.org'))),
    );
  });

  test('installed it in another folder: the folder with the program goes on PATH; a wrong one says why', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    final own = Directory(p.join(rig.browser.path, 'MySwift', 'usr', 'bin'))
      ..createSync(recursive: true);
    File(p.join(own.path, 'swift.exe')).writeAsStringSync('');
    final wrong = await rig.setup.useFolder(
      SetupToolId.swift,
      rig.browser.path,
    );
    expect(wrong, contains('swift.exe'));
    expect(rig.runner.addedToPath, isEmpty);
    final ok = await rig.setup.useFolder(
      SetupToolId.swift,
      p.join(rig.browser.path, 'MySwift'),
    );
    expect(ok, isNull);
    expect(rig.runner.addedToPath, [own.path]);
    // LLVM needs both programs.
    final llvm = Directory(p.join(rig.browser.path, 'LLVM', 'bin'))
      ..createSync(recursive: true);
    File(p.join(llvm.path, 'clang.exe')).writeAsStringSync('');
    expect(
      await rig.setup.useFolder(SetupToolId.llvm, llvm.path),
      contains('ld64.lld.exe'),
    );
    // VS Build Tools is found through Visual Studio Installer, not a folder.
    expect(SetupController.programsOf(SetupToolId.vs), isEmpty);
  });

  test('download sizes add up for the ticked tools', () async {
    final real = _Rig();
    addTearDown(real.dispose);
    final setup = SetupController(
      requirements: real.requirements,
      jobs: real.jobs,
      workDirectory: real.work.path,
      lock: lock,
      runner: real.runner,
      windows: true,
    );
    expect(
      setup.sizeOf(SetupToolId.swift),
      lock.pin('swift')!.download(arm64: false)!.size,
    );
    setup.selected.addAll([SetupToolId.swift, SetupToolId.python]);
    expect(
      setup.selectedBytes,
      lock.pin('swift')!.download(arm64: false)!.size! +
          lock.pin('python')!.download(arm64: false)!.size!,
    );
    setup.dispose();
  });

  test('formatBytes and formatTimeLeft read well', () {
    expect(formatBytes(2098337696), '2.1 GB');
    expect(formatBytes(639641329), '640 MB');
    expect(formatBytes(4474072), '4 MB');
    expect(formatTimeLeft(0, 100, 10), '10 s left');
    expect(formatTimeLeft(0, 6000, 10), '10 min left');
    expect(formatTimeLeft(null, 10, 1), isNull);
  });

  test('requiredBytes includes extraction buffer and tool sizes', () {
    final rig = _Rig();
    addTearDown(rig.dispose);
    rig.setup.selected.clear();
    rig.setup.selected.add(SetupToolId.vs);
    expect(rig.setup.requiredBytes, greaterThan(5000000000));
  });

  test(
    'installSelected aborts early when free disk space is insufficient',
    () async {
      final rig = _Rig();
      addTearDown(rig.dispose);
      await rig.engineChecked();
      await rig.setup.refresh();
      // Simulate low free space (e.g. 500 MB)
      rig.setup.freeBytes = 500000000;
      rig.setup.selected.add(SetupToolId.swift);
      final result = await rig.setup.installSelected();
      expect(result.failed, contains(SetupToolId.swift));
      expect(
        rig.setup.status(SetupToolId.swift).detail,
        contains('does not have enough free space'),
      );
      expect(rig.runner.runs, isEmpty);
    },
  );
}
