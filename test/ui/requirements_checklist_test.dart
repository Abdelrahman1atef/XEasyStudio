// then the Apple steps, the iPhone and the project (it replaced the 037-B
// checklist and its "Fix everything").
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/engine/engine_installer.dart';
import 'package:xeasy_studio/src/engine/sha256.dart';
import 'package:xeasy_studio/src/setup/setup_controller.dart';
import 'package:xeasy_studio/src/setup/setup_tools.dart';
import 'package:xeasy_studio/features/onboarding/requirements_checklist.dart';
import 'package:xeasy_studio/src/state/requirements.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../setup/setup_fakes.dart';
import '../support/fake_launcher.dart';
import 'app_test.dart' show pumpStudio, go, settle, check;

/// A PC with no Swift, no LLVM and no Xcode SDK (the "bare" doctor run).
final _bare = [
  check('Flutter project', 'Flutter SDK', 'success', 'Found'),
  check('iOS toolchain', 'swift', 'failure', 'Not found.'),
  check('iOS toolchain', 'clang++', 'failure', 'Not found.'),
  check(
    'iOS toolchain',
    'iOS clang',
    'failure',
    'Bad state: Darwin SDK is not installed.',
  ),
  check('iOS toolchain', 'Darwin SDK', 'failure', 'Missing or incomplete.'),
  check('iOS toolchain', 'AOT compiler (release)', 'success', 'Ready'),
  check('Deployment', 'Device service', 'success', 'Reachable'),
];

const _size = Size(1500, 4200);

/// The window opens by itself at launch while anything required fails.
Future<void> _close(WidgetTester tester) async {
  if (find.text('Close').evaluate().isNotEmpty) {
    await tester.tap(find.text('Close'));
    await settle(tester, 14);
  }
}

/// Closes the launch window, then opens the page again from Overview.
Future<void> _openChecklist(WidgetTester tester) async {
  await _close(tester);
  await go(tester, 'Overview');
  await tester.tap(find.text('Requirements').first);
  await settle(tester, 4);
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await settle(tester, 4);
}

void main() {
  test('host tools: Visual Studio is named on Windows only', () {
    expect(requirementWhat(RequirementId.hostTools), contains('Visual Studio'));
    final linux = requirementWhat(RequirementId.hostTools, windows: false);
    expect(linux, isNot(contains('Visual Studio')));
    expect(linux, contains('Swift, LLVM and Python'));
  });

  final readyDoctor = [
    check('Flutter project', 'Flutter SDK', 'success', 'Found'),
    check('iOS toolchain', 'swift', 'success', 'Found'),
    check('iOS toolchain', 'clang++', 'success', 'Found'),
    check('iOS toolchain', 'iOS clang', 'success', 'Ready'),
    check('iOS toolchain', 'Darwin SDK', 'success', 'Installed'),
    check('iOS toolchain', 'AOT compiler (release)', 'success', 'Ready'),
    check('Deployment', 'Authentication', 'success', 'Credentials are valid.'),
  ];

  testWidgets('first use shows setup even when requirements are ready', (
    tester,
  ) async {
    final settings = Settings();
    await pumpStudio(
      tester,
      doctor: readyDoctor,
      settings: settings,
      size: _size,
      closeRequirements: false,
    );
    expect(find.text('Set up XEasyStudio'), findsOneWidget);
    expect(settings.requirementsSeen, isTrue);
  });

  testWidgets('returning user with ready requirements goes straight to app', (
    tester,
  ) async {
    await pumpStudio(
      tester,
      doctor: readyDoctor,
      settings: Settings()..requirementsSeen = true,
      size: _size,
      closeRequirements: false,
    );
    expect(find.text('Set up XEasyStudio'), findsNothing);
  });

  testWidgets('returning user sees setup for missing required tools', (
    tester,
  ) async {
    await pumpStudio(
      tester,
      doctor: _bare,
      settings: Settings()..requirementsSeen = true,
      size: _size,
      closeRequirements: false,
    );
    expect(find.text('Set up XEasyStudio'), findsOneWidget);
  });

  testWidgets(
    'the page lists the tools, then the Apple steps, phone and project',
    (tester) async {
      await pumpStudio(tester, doctor: _bare, size: _size);
      await _openChecklist(tester);
      for (final title in [
        'XEasy engine (xcross)',
        if (Platform.isWindows) 'Visual Studio Build Tools',
        if (Platform.isWindows) 'LLVM (iOS clang, ld64.lld)',
        if (Platform.isWindows) 'Swift toolchain (Windows)',
        if (Platform.isWindows) 'Python',
        if (Platform.isWindows) 'pymobiledevice3',
        'Flutter SDK',
        'Xcode SDK',
        'Team key',
        'iPhone',
        'Project',
      ]) {
        expect(find.text(title), findsWidgets, reason: title);
      }
      expect(find.text('1. Tools'), findsOneWidget);
      expect(find.text('2. Apple steps'), findsOneWidget);
      expect(find.byKey(const ValueKey('tools-install')), findsOneWidget);
      expect(find.text('Check again'), findsOneWidget);
      expect(find.text('Fix everything'), findsNothing, reason: 'spec 045');
    },
  );

  testWidgets('a missing Xcode SDK does not make LLVM missing (attribution)', (
    tester,
  ) async {
    final llvmOnly = [
      check('iOS toolchain', 'swift', 'success', 'Found'),
      check('iOS toolchain', 'clang++', 'success', 'Found'),
      check(
        'iOS toolchain',
        'iOS clang',
        'failure',
        'Bad state: Darwin SDK is not installed.',
      ),
      check('iOS toolchain', 'Darwin SDK', 'failure', 'Missing or incomplete.'),
    ];
    final studio = await pumpStudio(tester, doctor: llvmOnly, size: _size);
    await _openChecklist(tester);
    expect(studio.services.requirements.missingHostTools, isEmpty);
    expect(
      find.text('Choose the Xcode.xip file you downloaded.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'one Install downloads, checks and installs every ticked tool, admin tools behind one prompt',
    (tester) async {
      final probe = FakeProbe({
        SetupToolId.vs: const ToolFinding.missing(),
        SetupToolId.llvm: const ToolFinding.missing(),
        SetupToolId.swift: const ToolFinding.missing(),
        SetupToolId.python: const ToolFinding.found(
          version: '3.14.0',
          path: r'C:\py\python.exe',
        ),
        SetupToolId.pymobiledevice3: const ToolFinding.found(
          version: '11.49.1',
        ),
        SetupToolId.git: const ToolFinding.found(version: '2.56.1'),
      });
      final runner = FakeInstallerRunner(probe: probe);
      final work = Directory.systemTemp.createTempSync('studio-setup-ui-');
      addTearDown(() => work.deleteSync(recursive: true));
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        setup: (requirements) => SetupController(
          requirements: requirements,
          jobs: requirements.jobs,
          workDirectory: work.path,
          lock: testLock(),
          probe: probe,
          runner: runner,
          downloader: FakeDownloader(),
          windows: true,
        ),
      );
      await _openChecklist(tester);
      await tester.runAsync(() => studio.services.setup.refresh());
      await settle(tester, 4);
      final setup = studio.services.setup;
      expect(
        setup.selected,
        containsAll([SetupToolId.vs, SetupToolId.llvm, SetupToolId.swift]),
        reason: 'what is missing is ticked',
      );
      expect(setup.selected, isNot(contains(SetupToolId.python)));
      await _tapKey(tester, 'tools-install');
      // Real file work and the test clock take turns until the run ends.
      for (var i = 0; i < 300 && setup.running; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(setup.running, isFalse, reason: 'the run ended');
      await settle(tester, 6);
      expect(runner.elevatedRuns, hasLength(1), reason: 'one Windows prompt');
      expect(runner.elevatedRuns.single, ['vs', 'llvm']);
      expect(runner.runs.map((f) => p.basename(f.path)), [
        'swift-6.4.2-RELEASE-windows10.exe',
      ]);
      expect(setup.status(SetupToolId.swift).phase, ToolPhase.installed);
      expect(find.byKey(const ValueKey('tools-result')), findsOneWidget);
    },
  );

  testWidgets(
    'AC-045-PATH a missing tool shows a folder field and what to choose; an installed one does not',
    (tester) async {
      final probe = FakeProbe({
        SetupToolId.vs: const ToolFinding.missing(),
        SetupToolId.llvm: const ToolFinding.missing(),
        SetupToolId.swift: const ToolFinding.missing(),
        SetupToolId.python: const ToolFinding.found(version: '3.14.0'),
        SetupToolId.pymobiledevice3: const ToolFinding.found(
          version: '11.49.1',
        ),
        SetupToolId.git: const ToolFinding.missing(),
      });
      final work = Directory.systemTemp.createTempSync('studio-setup-ui-');
      addTearDown(() => work.deleteSync(recursive: true));
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        setup: (requirements) => SetupController(
          requirements: requirements,
          jobs: requirements.jobs,
          workDirectory: work.path,
          lock: testLock(),
          probe: probe,
          runner: FakeInstallerRunner(probe: probe),
          downloader: FakeDownloader(),
          windows: true,
          environment: const {'ProgramFiles': r'C:\Program Files'},
        ),
      );
      await _openChecklist(tester);
      await tester.runAsync(() => studio.services.setup.refresh());
      await settle(tester, 4);
      for (final tool in ['swift', 'llvm', 'git']) {
        expect(
          find.byKey(ValueKey('tool-path-area-$tool')),
          findsOneWidget,
          reason: tool,
        );
      }
      expect(find.byKey(const ValueKey('tool-path-area-python')), findsNothing);
      expect(find.byKey(const ValueKey('tool-path-area-vs')), findsNothing);
      // A general path: the tool can be anywhere, only what to select is
      // named.
      expect(find.text(r'Select: <your Git folder>\cmd'), findsOneWidget);
      expect(find.text(r'Select: <your LLVM folder>\bin'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-path-hint-git')),
          matching: find.textContaining('the folder that has git.exe'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining(r'C:\Program Files'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-path-hint-llvm')),
          matching: find.textContaining('clang.exe and ld64.lld.exe'),
        ),
        findsOneWidget,
      );
      // A wrong folder says why under the field.
      final field = find.descendant(
        of: find.byKey(const ValueKey('tool-path-git')),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, work.path);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await settle(tester, 4);
      expect(find.textContaining('This folder has no git.exe'), findsOneWidget);
      // An installed tool offers the same box under Changeâ€¦.
      await _tapKey(tester, 'tool-change-python');
      expect(find.byKey(const ValueKey('tool-path-area-python')), findsOneWidget);
      expect(
        find.textContaining('Use a copy in another folder?'),
        findsOneWidget,
      );
      expect(find.text('Select: <your Python folder>'), findsOneWidget);
    },
  );

  testWidgets(
    'Download it myself: the link, the folder for the file, and how to install it outside',
    (tester) async {
      final probe = FakeProbe({
        SetupToolId.vs: const ToolFinding.missing(),
        SetupToolId.llvm: const ToolFinding.missing(),
        SetupToolId.swift: const ToolFinding.missing(),
        SetupToolId.python: const ToolFinding.missing(),
        SetupToolId.pymobiledevice3: const ToolFinding.missing(),
      });
      final work = Directory.systemTemp.createTempSync('studio-setup-ui-');
      final browser = Directory.systemTemp.createTempSync('studio-browser-ui-');
      addTearDown(() {
        work.deleteSync(recursive: true);
        browser.deleteSync(recursive: true);
      });
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        setup: (requirements) => SetupController(
          requirements: requirements,
          jobs: requirements.jobs,
          workDirectory: work.path,
          lock: testLock(),
          probe: probe,
          runner: FakeInstallerRunner(probe: probe),
          downloader: FakeDownloader(),
          windows: true,
          browserDownloads: () async => browser.path,
        ),
      );
      await _openChecklist(tester);
      await tester.runAsync(() => studio.services.setup.refresh());
      await settle(tester, 4);
      expect(
        find.byKey(const ValueKey('tool-manual-area-swift')),
        findsNothing,
      );
      await _tapKey(tester, 'tool-manual-swift');
      expect(
        find.byKey(const ValueKey('tool-manual-area-swift')),
        findsOneWidget,
      );
      expect(studio.services.setup.isManual(SetupToolId.swift), isTrue);
      expect(find.text('swift-6.4.2-RELEASE-windows10.exe'), findsOneWidget);
      expect(find.textContaining(p.join(work.path, 'swift')), findsWidgets);
      expect(find.textContaining('Or install it yourself'), findsOneWidget);
      expect(find.text('Not found yet.'), findsOneWidget);
      await _tapKey(tester, 'tool-manual-open-swift');
      expect(
        studio.launcher.opened,
        contains(startsWith('https://download.swift.org/')),
      );
      // The browser saved it in Downloads: Look again finds it.
      File(p.join(browser.path, 'swift-6.4.2-RELEASE-windows10.exe'))
          .writeAsBytesSync(fakeInstallerBytes);
      await _tapKey(tester, 'tool-manual-look-swift');
      expect(
        find.byKey(const ValueKey('tool-manual-found-swift')),
        findsOneWidget,
      );
      // Back to Studio's own download.
      await _tapKey(tester, 'tool-manual-swift');
      expect(
        find.byKey(const ValueKey('tool-manual-area-swift')),
        findsNothing,
      );
      expect(studio.services.setup.isManual(SetupToolId.swift), isFalse);
    },
  );

  testWidgets(
    'with no engine nothing that needs it runs, and setup opens with it ticked',
    (tester) async {
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        closeRequirements: false,
        engineAvailable: () async => false,
      );
      expect(find.text('Set up XEasyStudio'), findsOneWidget);
      expect(studio.commands, isNot(contains('--version')));
      expect(studio.commands, isNot(contains('flutter doctor')));
      expect(studio.commands.where((c) => c.startsWith('devices')), isEmpty);
      expect(find.text('Installed after the engine.'), findsWidgets);
      expect(
        studio.services.setup.selected,
        containsAll([SetupToolId.engine, SetupToolId.flutter]),
        reason: 'the engine is ticked, and Flutter comes after it',
      );
    },
  );

  testWidgets(
    '"Setup incomplete" shows in the top bar and there is no permanent dismiss',
    (tester) async {
      // A settings file written by an older version that had "Close for good".
      final dir = Directory.systemTemp.createTempSync('studio-old-settings-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, 'settings.json'))
          .writeAsStringSync('{"wizardDismissed": true}');
      final settings = (await tester.runAsync(() => Settings.load(dir.path)))!;
      expect(settings.skipRequirementsAtLaunch, isFalse);
      await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        settings: settings,
        closeRequirements: false,
      );
      expect(find.text('Set up XEasyStudio'), findsOneWidget);
      expect(find.byKey(const ValueKey('tools-install')), findsOneWidget);
      await _close(tester);
      expect(find.text('Set up XEasyStudio'), findsNothing);
      expect(
        find.text('Setup incomplete'),
        findsOneWidget,
        reason: 'the chip stays',
      );
    },
  );

  testWidgets(
    'Settings shows the same page and none of the old toolchain cards',
    (tester) async {
      await pumpStudio(tester, doctor: _bare, size: _size);
      await go(tester, 'Settings');
      expect(find.byKey(const ValueKey('tools-panel')), findsOneWidget);
      expect(find.text('XEasy engine (xcross)'), findsOneWidget);
      expect(find.text('Install missing tools'), findsNothing);
    },
  );

  testWidgets(
    'the Xcode row picks the xip, asks before installing, and can remove',
    (tester) async {
      final settings = Settings()..xcodeXip = r'C:\dl\Xcode_26.xip';
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        settings: settings,
      );
      await _openChecklist(tester);
      await tester.ensureVisible(find.text('Install SDK'));
      await tester.tap(find.text('Install SDK'));
      await settle(tester, 3);
      expect(find.text('Install the Xcode SDK?'), findsOneWidget);
      expect(find.textContaining(r'C:\dl\Xcode_26.xip'), findsWidgets);
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text('Install'),
        ),
      );
      await settle(tester, 6);
      expect(studio.commands, contains(r'sdk install C:\dl\Xcode_26.xip'));
    },
  );

  testWidgets(
    'the Xcode SDK waits for Swift: xcross needs it to unpack the xip',
    (tester) async {
      final probe = FakeProbe({SetupToolId.swift: const ToolFinding.missing()});
      final work = Directory.systemTemp.createTempSync('studio-setup-ui-');
      addTearDown(() => work.deleteSync(recursive: true));
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        settings: Settings()..xcodeXip = r'C:\dl\Xcode_26.xip',
        setup: (requirements) => SetupController(
          requirements: requirements,
          jobs: requirements.jobs,
          workDirectory: work.path,
          lock: testLock(),
          probe: probe,
          runner: FakeInstallerRunner(probe: probe),
          downloader: FakeDownloader(),
          windows: true,
        ),
      );
      await _openChecklist(tester);
      await tester.runAsync(() => studio.services.setup.refresh());
      await settle(tester, 4);
      expect(find.byKey(const ValueKey('xcode-sdk-waits')), findsOneWidget);
      expect(find.textContaining('Install Swift first'), findsWidgets);
      await _tapKey(tester, 'xcode-sdk-install');
      expect(find.text('Install the Xcode SDK?'), findsNothing);
      expect(
        studio.commands,
        isNot(contains(r'sdk install C:\dl\Xcode_26.xip')),
      );
      // Swift installed: the button works.
      probe.results[SetupToolId.swift] = const ToolFinding.found(
        version: '6.4.2',
      );
      await tester.runAsync(() => studio.services.setup.refresh());
      await settle(tester, 4);
      expect(find.byKey(const ValueKey('xcode-sdk-waits')), findsNothing);
      await _tapKey(tester, 'xcode-sdk-install');
      expect(find.text('Install the Xcode SDK?'), findsOneWidget);
    },
  );

  group('the engine row', () {
    late Directory config;
    setUp(
      () => config = Directory.systemTemp.createTempSync('studio-checklist-'),
    );
    tearDown(() => config.deleteSync(recursive: true));

    EngineInstaller installer({required bool goodHash}) {
      final bytes = utf8.encode('zip');
      return EngineInstaller(
        fetcher: _Fetcher(goodHash ? Sha256.hex(bytes) : '0' * 64, bytes),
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
    }

    testWidgets('Changeâ€¦ â†’ Reinstall installs the engine with no question', (
      tester,
    ) async {
      final engine = installer(goodHash: true);
      await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        engineInstaller: engine,
      );
      await _openChecklist(tester);
      await _tapKey(tester, 'tool-change-engine');
      await _tapKey(tester, 'tool-reinstall-engine');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await settle(tester, 8);
      expect(
        engine.executable,
        isNotNull,
        reason: 'installed under <config>/xcross',
      );
    });

    testWidgets('a checksum mismatch installs nothing and the row says so', (
      tester,
    ) async {
      final engine = installer(goodHash: false);
      await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        engineInstaller: engine,
      );
      await _openChecklist(tester);
      await _tapKey(tester, 'tool-change-engine');
      await _tapKey(tester, 'tool-reinstall-engine');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await settle(tester, 8);
      expect(engine.executable, isNull);
      expect(find.byKey(const ValueKey('tool-detail-engine')), findsOneWidget);
      expect(find.textContaining('does not match its SHA-256'), findsWidgets);
      expect(find.byKey(const ValueKey('tool-retry-engine')), findsOneWidget);
    });

    testWidgets('the xcross file field sets the engine and checks it', (
      tester,
    ) async {
      const chosen = r'C:\tools\xcross\bin\xcross.exe';
      final settings = Settings();
      final studio = await pumpStudio(
        tester,
        doctor: _bare,
        size: _size,
        settings: settings,
      );
      await _openChecklist(tester);
      await _tapKey(tester, 'tool-change-engine');
      final field = find.descendant(
        of: find.byKey(const ValueKey('engine-path')),
        matching: find.byType(TextField),
      );
      expect(field, findsOneWidget);
      int reads() => studio.commands.where((c) => c == '--version').length;
      final before = reads();
      await tester.enterText(field, chosen);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 6);
      expect(settings.invocation.executable, chosen);
      expect(reads(), greaterThan(before), reason: 'the engine is read again');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('engine-in-use'))).data,
        'Using: $chosen',
      );
    });
  });
}

class _Fetcher implements ReleaseFetcher {
  _Fetcher(this.hash, this.bytes);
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
