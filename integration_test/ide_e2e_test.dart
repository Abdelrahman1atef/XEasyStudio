// End-to-end check of the IDE on real Windows (spec 044 Phase 8): real git,
// the real Dart analysis server, a real terminal (ConPTY) and the real
// window. Saves screenshots for review.
//
//   flutter test integration_test/ide_e2e_test.dart -d windows ^
//     --dart-define=SHOTS_DIR=D:\path\to\shots
//
// Nothing here touches the owner's Studio settings: everything is in memory.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/src/cli/process_launcher.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/workbench/actions.dart';
import 'package:xeasy_studio/src/workbench/ide_services.dart';
import 'package:xeasy_studio/src/workbench/ide_settings.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';
import 'package:xterm/xterm.dart';

const _shots = String.fromEnvironment('SHOTS_DIR');
final _appKey = GlobalKey(debugLabel: 'app');

Future<void> _wait(WidgetTester tester, [int ms = 300]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump();
  }
}

Future<bool> _until(
  WidgetTester tester,
  bool Function() done, {
  int seconds = 60,
}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    if (done()) return true;
    await _wait(tester, 250);
  }
  return done();
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  await _wait(tester, 400);
  // The boundary around the whole app, so dialogs and popups are included.
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_appKey),
  );
  final image = await boundary.toImage(pixelRatio: 1);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  Directory(_shots).createSync(recursive: true);
  File(p.join(_shots, '$name.png'))
      .writeAsBytesSync(data!.buffer.asUint8List());
}

Future<ProcessResult> _git(String dir, List<String> args) =>
    Process.run('git', args, workingDirectory: dir);

Future<Directory> _makeProject() async {
  final dir = Directory.systemTemp.createTempSync('ide_e2e');
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync(
    'name: demo_app\ndescription: IDE demo\nenvironment:\n  sdk: ^3.0.0\n',
  );
  final main = File(p.join(dir.path, 'lib', 'main.dart'))
    ..createSync(recursive: true);
  main.writeAsStringSync('''
/// A small demo for the IDE screenshots.
int twice(int value) => value * 2;

class Greeter {
  Greeter(this.name);
  final String name;

  String greet() => 'Hello, \$name! Ù…Ø±Ø­Ø¨Ø§';
}

void main() {
  final greeter = Greeter('Studio');
  print(greeter.greet());
  print(twice(21));
}
''');
  File(p.join(dir.path, 'test', 'demo_test.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      "void main() {\n  group('math', () {\n    test('twice', () {});\n  });\n}\n",
    );
  File(p.join(dir.path, '.gitignore'))
      .writeAsStringSync('.dart_tool/\nbuild/\n');
  for (final args in [
    ['init', '-q', '-b', 'main'],
    ['config', 'user.email', 'ide@test.local'],
    ['config', 'user.name', 'IDE Test'],
    ['config', 'commit.gpgsign', 'false'],
    ['add', '-A'],
    ['commit', '-q', '-m', 'First commit'],
    ['checkout', '-q', '-b', 'feature/greeting'],
  ]) {
    await _git(dir.path, args);
  }
  main.writeAsStringSync(
    main.readAsStringSync().replaceFirst(
      "print(twice(21));",
      "print(twice(21));\n  print(greeter.greet().length);",
    ),
  );
  await _git(dir.path, ['commit', '-q', '-am', 'Print the greeting length']);
  // Uncommitted work: a modified line, a new file, and an error.
  main.writeAsStringSync(
    main.readAsStringSync().replaceFirst(
      "final greeter = Greeter('Studio');",
      "final greeter = Greeter('IDE');\n  undefinedThing;",
    ),
  );
  File(p.join(dir.path, 'lib', 'widgets.dart'))
      .writeAsStringSync('// New file\n');
  return dir;
}

String? _flutterRoot() {
  final exe = Platform.resolvedExecutable.toLowerCase();
  if (exe.contains('flutter')) {
    final i = exe.indexOf(p.join('bin', 'cache'));
    if (i > 0) return Platform.resolvedExecutable.substring(0, i - 1);
  }
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null) return env;
  const known =
      r'D:\Programing\flutter_versions\flutter_windows_3.47.0-stable\flutter';
  return Directory(known).existsSync() ? known : null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the IDE on real Windows: editor, analysis, git, terminal', (
    tester,
  ) async {
    final dir = await _makeProject();
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Processes may still hold files for a moment.
      }
    });
    final host = HostPlatform.current();
    final launcher = IoProcessLauncher(host);
    final settings = Settings()
      ..skipRequirementsAtLaunch = true
      ..theme = ThemePreference.dark;
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    final ideSettings = IdeSettings(layout: WindowLayout.ide)
      ..recentProjects = [dir.path]
      ..trustedProjects = [dir.path]
      ..flutterSdk = _flutterRoot();
    final ide = IdeServices(settings: ideSettings, launcher: IoToolLauncher());
    final services = StudioServices(
      host: host,
      launcher: launcher,
      settings: settings,
      jobs: jobs,
      ide: ide,
    );
    await tester.binding.setSurfaceSize(const Size(1600, 940));
    await tester.pumpWidget(
      RepaintBoundary(
        key: _appKey,
        child: StudioApp(services: services, startupChecks: false),
      ),
    );
    await _wait(tester, 500);

    // No startup checks: open the project as the shell would at launch.
    expect(
      ide.environment.dartExecutable,
      isNotNull,
      reason: 'the Flutter SDK must be found',
    );
    final recent = find.text(p.basename(dir.path));
    expect(
      await _until(tester, () => recent.evaluate().isNotEmpty, seconds: 5),
      isTrue,
    );
    await _shot(tester, '01-welcome');
    await tester.tap(recent.first);
    expect(
      await _until(tester, () => find.text('lib').evaluate().isNotEmpty),
      isTrue,
    );

    await _wait(tester, 800);
    await tester.tap(find.text('lib').first);
    final found = await _until(
      tester,
      () => find.text('main.dart').evaluate().isNotEmpty,
      seconds: 10,
    );
    if (!found) await _shot(tester, '00-tree-problem');
    expect(found, isTrue, reason: 'lib should expand');
    await tester.tap(find.text('main.dart'));
    await _wait(tester, 80);
    await tester.tap(find.text('main.dart'));
    expect(
      await _until(tester, () => find.byType(CodeEditor).evaluate().isNotEmpty),
      isTrue,
    );
    final analysed = await _until(
      tester,
      () =>
          find.textContaining('undefinedThing').evaluate().isNotEmpty ||
          find.byIcon(Icons.error).evaluate().isNotEmpty,
      seconds: 90,
    );
    expect(
      analysed,
      isTrue,
      reason: 'diagnostics should arrive from dart language-server',
    );
    await _wait(tester, 1500);
    await _shot(tester, '02-editor-diagnostics-git');

    // Completion: type "gree" after "print(" on a new line.
    final controller = tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .controller!;
    // Inside main(), after the last print, where "greeter" is in scope.
    final line = controller.codeLines.length - 3;
    controller.selection = CodeLineSelection.collapsed(
      index: line,
      offset: controller.codeLines[line].length,
    );
    controller.replaceSelection('\n  gree');
    await _wait(tester, 300);
    await ide.actions.perform(IdeActionIds.completion);
    await _wait(tester, 2500);
    await _shot(tester, '03-completion');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    controller.undo();
    await _wait(tester, 300);

    // Terminal (real ConPTY).
    await ide.actions.perform(IdeActionIds.toolWindow('terminal'));
    expect(
      await _until(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        seconds: 20,
      ),
      isTrue,
    );
    await _wait(tester, 4000);
    await _shot(tester, '04-terminal');

    // Commit tool window and git log.
    await ide.actions.perform(IdeActionIds.toolWindow('commit'));
    await _wait(tester, 1200);
    await ide.actions.perform(IdeActionIds.toolWindow('git'));
    await _wait(tester, 2500);
    await _shot(tester, '05-commit-and-log');

    // Search Everywhere.
    // Dialog actions finish when the dialog closes: do not wait for them.
    unawaited(ide.actions.perform(IdeActionIds.searchEverywhere));
    await _wait(tester, 400);
    await tester.enterText(find.byType(TextField).last, 'gree');
    await _wait(tester, 1500);
    await _shot(tester, '06-search-everywhere');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _wait(tester, 400);

    // Settings.
    unawaited(ide.actions.perform(IdeActionIds.settings));
    await _wait(tester, 400);
    await tester.tap(
      find
          .descendant(
            of: find.byType(Dialog),
            matching: find.text('Environment'),
          )
          .first,
    );
    await _wait(tester, 800);
    await _shot(tester, '07-settings-environment');
    await tester.tap(find.byTooltip('Close'));
    await _wait(tester, 400);

    // Light theme.
    settings.update((s) => s.theme = ThemePreference.light);
    await _wait(tester, 800);
    await _shot(tester, '08-light-theme');
    settings.update((s) => s.theme = ThemePreference.dark);

    // spec 044 Â§4.5: idle memory, Studio and the analysis server apart.
    await _wait(tester, 1500);
    final studioMb = ProcessInfo.currentRss ~/ (1024 * 1024);
    final server = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "(Get-CimInstance Win32_Process -Filter \"CommandLine like '%language-server%'\" | "
          'Measure-Object -Property WorkingSetSize -Sum).Sum',
    ]);
    final serverMb =
        (int.tryParse('${server.stdout}'.trim()) ?? 0) ~/ (1024 * 1024);
    // ignore: avoid_print
    print('MEMORY studio=${studioMb}MB analysisServer=${serverMb}MB');
    expect(studioMb, lessThan(600), reason: 'idle Studio memory target (Â§4.5)');

    await ide.runExitHooks();
    await _wait(tester, 500);
  }, timeout: const Timeout(Duration(minutes: 6)));
}
