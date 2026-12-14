import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/features/workbench/ide_shell.dart';
import 'package:xeasy_studio/features/workbench/welcome_screen.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/engine/engine_installer.dart';
import 'package:xeasy_studio/src/env/environment_service.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/workbench/actions.dart';
import 'package:xeasy_studio/src/workbench/ide_services.dart';
import 'package:xeasy_studio/src/workbench/ide_settings.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';

import '../support/fake_launcher.dart';

/// Every IDE tool process "fails to start": no git, no analysis server.
/// The shell must still work (spec 044 §4.4: unknown is never success).
class _NoTools extends ToolLauncher {
  final List<List<String>> started = [];

  @override
  Future<ToolProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String> environment = const {},
  }) async {
    started.add([executable, ...arguments]);
    throw const ProcessException('none', [], 'not available in tests');
  }
}

/// Lets real file I/O finish: each await step of an async chain needs
/// real time (runAsync) and then a pump to run its continuation.
Future<void> _io(WidgetTester tester, [int ms = 150]) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(Duration(milliseconds: ms ~/ 4 + 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<({StudioServices services, IdeServices ide})> _pump(
  WidgetTester tester, {
  required IdeSettings ideSettings,
  bool skipSetup = true,
  Future<bool> Function()? engineAvailable,
  void Function(StudioServices services)? before,
}) async {
  await tester.binding.setSurfaceSize(const Size(1500, 950));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final launcher = FakeLauncher(
    onStart: (process, arguments) => process.exit(0),
  );
  final settings = Settings()..skipRequirementsAtLaunch = skipSetup;
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => const XcrossInvocation.binary(),
  );
  final tools = _NoTools();
  final ide = IdeServices(
    settings: ideSettings,
    launcher: tools,
    environment: EnvironmentService(
      settings: ideSettings,
      launcher: tools,
      processEnvironment: const {},
    ),
  );
  final services = StudioServices(
    host: HostPlatform.current(),
    launcher: launcher,
    settings: settings,
    jobs: jobs,
    ide: ide,
    engineAvailable: engineAvailable,
  );
  before?.call(services);
  await tester.pumpWidget(StudioApp(services: services));
  await _io(tester);
  return (services: services, ide: ide);
}

/// A few frames (pumpAndSettle never ends while a spinner animates).
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Unmounts the app and lets its timers (settings save, layout save) run.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _io(tester, 200);
  await tester.pump(const Duration(seconds: 2));
}

Directory _project() {
  final dir = Directory.systemTemp.createTempSync('ide_shell');
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
  File(p.join(dir.path, 'lib', 'main.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync('void main() {\n  print("hi");\n}\n');
  File(p.join(dir.path, 'test', 'a_test.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync("void main() {\n  test('x', () {});\n}\n");
  return dir;
}

void main() {
  testWidgets('without a project the IDE shows the welcome screen and menus', (
    tester,
  ) async {
    await _pump(tester, ideSettings: IdeSettings(layout: WindowLayout.ide));
    expect(find.byType(IdeShell), findsOneWidget);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    for (final menu in [
      'File',
      'Edit',
      'View',
      'Navigate',
      'Code',
      'Refactor',
      'Build',
      'Run',
      'Git',
      'Tools',
      'Window',
      'Help',
    ]) {
      expect(find.text(menu), findsOneWidget, reason: menu);
    }
    expect(find.text('Open…'), findsOneWidget);
    expect(find.text('Projects you open appear here.'), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('the classic layout is still the default in tests (AC-044-10)', (
    tester,
  ) async {
    await _pump(tester, ideSettings: IdeSettings());
    expect(find.byType(IdeShell), findsNothing);
    await _finish(tester);
  });

  testWidgets(
    'a project opens: tree, editor, edit, save keeps CRLF (AC-044-1)',
    (tester) async {
      final dir = _project();
      addTearDown(() => dir.deleteSync(recursive: true));
      final main = p.join(dir.path, 'lib', 'main.dart');
      File(main)
          .writeAsStringSync('void main() {\r\n  print("مرحبا");\r\n}\r\n');
      final ide = IdeSettings(layout: WindowLayout.ide)
        ..recentProjects = [dir.path]
        ..trustedProjects = [dir.path];
      final app = await _pump(tester, ideSettings: ide);
      await _io(tester, 300);
      await _io(tester, 300);

      expect(find.text('lib'), findsOneWidget);
      expect(find.text('pubspec.yaml'), findsOneWidget);
      await tester.tap(find.text('lib'));
      await _io(tester);
      expect(find.text('main.dart'), findsOneWidget);
      await tester.tap(find.text('main.dart'));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.text('main.dart'));
      await _io(tester, 200);
      await _io(tester, 200);
      expect(find.byType(CodeEditor), findsOneWidget);

      final editor = tester.widget<CodeEditor>(find.byType(CodeEditor));
      final controller = editor.controller!;
      expect(controller.text, 'void main() {\n  print("مرحبا");\n}\n');
      controller.selection = const CodeLineSelection.collapsed(
        index: 0,
        offset: 0,
      );
      controller.replaceSelection('// edited\n');
      await tester.pump();
      expect(find.byTooltip('Unsaved changes'), findsOneWidget);

      // The save does real file I/O: start it, then let the I/O finish.
      unawaited(app.ide.actions.perform(IdeActionIds.save));
      await _io(tester, 300);
      expect(
        File(main).readAsStringSync(),
        '// edited\r\nvoid main() {\r\n  print("مرحبا");\r\n}\r\n',
      );
      expect(find.byTooltip('Unsaved changes'), findsNothing);

      await _finish(tester);
    },
  );

  testWidgets(
    'Shift Shift opens Search Everywhere; files and actions are found',
    (tester) async {
      final dir = _project();
      addTearDown(() => dir.deleteSync(recursive: true));
      final ide = IdeSettings(layout: WindowLayout.ide)
        ..recentProjects = [dir.path]
        ..trustedProjects = [dir.path];
      final app = await _pump(tester, ideSettings: ide);
      await _io(tester, 400);
      await _io(tester, 400);

      for (var i = 0; i < 2; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _frames(tester);
      expect(find.text('Search Everywhere'), findsWidgets);
      await tester.enterText(find.byType(TextField).last, 'a_test');
      await tester.pump();
      expect(find.text('a_test.dart'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'commit');
      await tester.pump();
      expect(find.text('Commit…'), findsOneWidget);
      // Disabled actions say why.
      expect(
        find.text(
          app.ide.environment.git == null
              ? 'git was not found on this PC.'
              : 'This project is not in a git repository.',
        ),
        findsWidgets,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      await _finish(tester);
    },
  );

  testWidgets(
    'an untrusted project opens in safe mode and runs nothing (AC-044-8)',
    (tester) async {
      final dir = _project();
      addTearDown(() => dir.deleteSync(recursive: true));
      final ide = IdeSettings(layout: WindowLayout.ide)
        ..recentProjects = [dir.path];
      final app = await _pump(tester, ideSettings: ide);
      await _io(tester, 400);
      await _io(tester, 300);
      expect(find.textContaining('Safe mode'), findsWidgets);
      final tools = app.ide.launcher as _NoTools;
      final before = tools.started.length;
      expect(
        app.ide.actions[IdeActionIds.pubGet]!.whyDisabled,
        contains('safe mode'),
      );
      expect(await app.ide.actions.perform(IdeActionIds.pubGet), isFalse);
      expect(await app.ide.actions.perform(IdeActionIds.runTests), isFalse);
      expect(await app.ide.actions.perform('tools.terminal'), isFalse);
      expect(
        tools.started.where((s) => s.contains('language-server')),
        isEmpty,
        reason: 'no analysis server in safe mode',
      );
      expect(tools.started.length - before, 0);
      await _finish(tester);
    },
  );

  testWidgets(
    'the IDE opens the project chosen in the classic layout, not an older one',
    (tester) async {
      final older = _project();
      final chosen = _project();
      addTearDown(() {
        older.deleteSync(recursive: true);
        chosen.deleteSync(recursive: true);
      });
      final ide = IdeSettings(layout: WindowLayout.ide)
        ..recentProjects = [older.path];
      final app = await _pump(
        tester,
        ideSettings: ide,
        before: (s) => s.settings.projectPath = chosen.path,
      );
      await _io(tester, 400);
      await _io(tester, 300);
      expect(
        p.equals(app.ide.settings.recentProjects.first, chosen.path),
        isTrue,
      );
      expect(
        app.services.settings.projectPath,
        chosen.path,
        reason: 'the classic choice is not overwritten by the older project',
      );
      await _finish(tester);
    },
  );

  testWidgets('a project chosen on a Studio page in the IDE opens there too', (
    tester,
  ) async {
    final first = _project();
    final next = _project();
    final plain = Directory.systemTemp.createTempSync('ide_shell_plain');
    addTearDown(() {
      first.deleteSync(recursive: true);
      next.deleteSync(recursive: true);
      plain.deleteSync(recursive: true);
    });
    final ide = IdeSettings(layout: WindowLayout.ide)
      ..recentProjects = [first.path];
    final app = await _pump(tester, ideSettings: ide);
    await _io(tester, 400);
    await _io(tester, 300);
    expect(p.equals(app.ide.settings.recentProjects.first, first.path), isTrue);

    // Not a Flutter project (or a half-typed path): nothing changes.
    unawaited(app.services.settings.update((s) => s.projectPath = plain.path));
    await tester.pump(const Duration(milliseconds: 500));
    await _io(tester, 300);
    expect(p.equals(app.ide.settings.recentProjects.first, first.path), isTrue);

    // The project dashboard's Open project picks another one: the IDE follows.
    unawaited(app.services.settings.update((s) => s.projectPath = next.path));
    await tester.pump(const Duration(milliseconds: 500));
    await _io(tester, 400);
    await _io(tester, 300);
    expect(p.equals(app.ide.settings.recentProjects.first, next.path), isTrue);
    await _finish(tester);
  });

  testWidgets('settings open with every page', (tester) async {
    await _pump(tester, ideSettings: IdeSettings(layout: WindowLayout.ide));
    final ide = tester.widget<StudioApp>(find.byType(StudioApp)).services.ide;
    unawaited(ide.actions.perform(IdeActionIds.settings));
    await _frames(tester);
    for (final page in [
      'Appearance & layout',
      'Keymap',
      'Editor',
      'Environment',
      'Version control',
      'Tools',
    ]) {
      await tester.tap(
        find
            .descendant(of: find.byType(Dialog), matching: find.text(page))
            .first,
      );
      await _frames(tester);
    }
    expect(find.text('External tools'), findsWidgets);
    await tester.tap(
      find
          .descendant(of: find.byType(Dialog), matching: find.text('Keymap'))
          .first,
    );
    await _frames(tester);
    expect(find.text('Android Studio'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await _frames(tester);
    await _finish(tester);
  });

  // spec 045: the IDE layout (the default) starts like the classic one.
  testWidgets(
    'with no engine the IDE opens setup and runs nothing that needs it',
    (tester) async {
      final rig = await _pump(
        tester,
        ideSettings: IdeSettings(layout: WindowLayout.ide),
        skipSetup: false,
        engineAvailable: () async => false,
      );
      await _frames(tester);
      expect(find.text('Set up XEasyStudio'), findsOneWidget);
      final launcher = rig.services.launcher as FakeLauncher;
      expect(
        launcher.starts.map((s) => s.arguments.join(' ')),
        isNot(contains('--version')),
      );
      await _finish(tester);
    },
  );

  testWidgets('a newer engine shows the update bar in the IDE layout too', (
    tester,
  ) async {
    await _pump(
      tester,
      ideSettings: IdeSettings(layout: WindowLayout.ide),
      before: (services) {
        services.settings.managedXcross = r'C:\x\xcross\bin\xcross.exe';
        services.requirements.engineUpdate = EngineUpdateStatus.available;
      },
    );
    await _frames(tester);
    expect(find.byKey(const ValueKey('engine-update-banner')), findsOneWidget);
    expect(find.text('Update engine'), findsOneWidget);
    await _finish(tester);
  });
}
