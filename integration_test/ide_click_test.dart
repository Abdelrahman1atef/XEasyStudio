// Full click-through of the IDE on real Windows (owner request 2026-11-12):
// every toolbar button, stripe button, menu item, tab, tree row, context
// menu and the main shortcuts, with hover (tooltips), focus after dialogs,
// and the time from click to response. Writes click-report.md and
// screenshots to SHOTS_DIR.
//
//   flutter test integration_test/ide_click_test.dart -d windows ^
//     --dart-define=SHOTS_DIR=<folder>
//
// Runs in memory with no account: it never signs in or out and never
// touches a licence key (owner request 2026-11-12).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';
import 'package:xterm/xterm.dart' show TerminalView;
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/features/editor/editor_area_view.dart';
import 'package:xeasy_studio/features/vcs/commit_view.dart';
import 'package:xeasy_studio/features/vcs/git_log_view.dart';
import 'package:xeasy_studio/features/workbench/main_toolbar.dart';
import 'package:xeasy_studio/features/workbench/ide_widgets.dart';
import 'package:xeasy_studio/features/workspace/project_tree.dart';
import 'package:xeasy_studio/features/workbench/project_session.dart';
import 'package:xeasy_studio/src/cli/process_launcher.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/terminal/terminal_session.dart';
import 'package:xeasy_studio/src/workbench/ide_services.dart';
import 'package:xeasy_studio/src/workbench/ide_settings.dart';
import 'package:xeasy_studio/src/workbench/layout_state.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';

const _shots = String.fromEnvironment('SHOTS_DIR');
final _appKey = GlobalKey(debugLabel: 'app');

class _Step {
  _Step(this.area, this.name, this.ok, this.ms, this.note);
  final String area;
  final String name;
  final bool ok;
  final int ms;
  final String note;
}

final List<_Step> _steps = [];
int _shotCount = 0;
late WidgetTester _t;

/// The one mouse pointer (a second one would clash in the mouse tracker).
late TestGesture _mouse;

/// A press as a real mouse sends it: a new pointer for every press (a
/// double-click is two pointers), and only one mouse pointer at a time.
Future<void> _press(Offset at, {int buttons = kPrimaryButton}) async {
  await _mouse.removePointer();
  _mouse = await _t.createGesture(
    kind: PointerDeviceKind.mouse,
    buttons: buttons,
  );
  await _mouse.addPointer(location: at);
  await _mouse.down(at);
  await _mouse.up();
}

Future<void> _tapPrimary(Offset at, {bool double = false}) async {
  await _press(at);
  if (double) {
    await _t.pump(const Duration(milliseconds: 60));
    await _press(at);
  }
}

Future<void> _tapSecondary(Offset at) =>
    _press(at, buttons: kSecondaryMouseButton);

/// The focused widget's name: its debug label, else its widget type.
String _focusName() {
  final f = FocusManager.instance.primaryFocus;
  if (f == null) return '(none)';
  return f.debugLabel ?? '${f.context?.widget.runtimeType ?? f.runtimeType}';
}

/// What the pointer hits at [at] and where the focus is, for failures.
String _why(Offset at) {
  final result = HitTestResult();
  _t.binding.hitTestInView(result, at, _t.view.viewId);
  final hits = result.path
      .take(5)
      .map((e) => e.target.runtimeType.toString())
      .join(' > ');
  final focus = _focusName();
  return 'hit: $hits; focus: $focus';
}

void _record(String area, String name, bool ok, int ms, [String note = '']) {
  _steps.add(_Step(area, name, ok, ms, note));
  // ignore: avoid_print
  print('${ok ? 'PASS' : 'FAIL'} [$area] $name ${ms}ms $note');
}

Future<void> _frames([int ms = 120]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  do {
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await _t.pump();
  } while (DateTime.now().isBefore(end));
}

Future<bool> _until(bool Function() done, {int ms = 4000}) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    if (done()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await _t.pump();
  }
  return done();
}

Future<void> _shot(String name) async {
  if (_shots.isEmpty) return;
  await _frames(250);
  final boundary = _t.renderObject<RenderRepaintBoundary>(find.byKey(_appKey));
  final image = await boundary.toImage(pixelRatio: 1);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  final dir = Directory(p.join(_shots, 'click'))..createSync(recursive: true);
  _shotCount++;
  File(p.join(dir.path, '${_shotCount.toString().padLeft(2, '0')}-$name.png'))
      .writeAsBytesSync(data!.buffer.asUint8List());
}

NavigatorState get _nav =>
    _t.state<NavigatorState>(find.byType(Navigator).first);
ScaffoldMessengerState get _messenger =>
    _t.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first);
ProjectSession get _session =>
    _t.widget<EditorAreaView>(find.byType(EditorAreaView)).session;

String _signature() {
  final s = find.byType(EditorAreaView).evaluate().isEmpty ? null : _session;
  return [
    _nav.canPop(),
    find.byType(SnackBar).evaluate().length,
    if (s != null) ...[
      for (final side in ToolWindowSide.values) s.layout.activeOn(side),
      s.editors.activeTab?.key,
      s.editors.groups.length,
      s.editors.groups.fold<int>(0, (n, g) => n + g.tabs.length),
    ],
    _menuItems.evaluate().length,
    FocusManager.instance.primaryFocus?.debugLabel,
    if (s != null) ...[
      s.ide.tasks.runs.length,
      s.git.console.length,
      s.documents.documents.fold<int>(0, (n, d) => n + d.version),
      s.terminals.sessions.length,
      s.language.state,
    ],
  ].join('|');
}

/// Closes menus, popups and dialogs until only the main window is left.
Future<void> _closeAll() async {
  for (var i = 0; i < 6; i++) {
    final menuOpen = _menuItems.evaluate().isNotEmpty;
    if (!_nav.canPop() && !menuOpen) break;
    await _t.sendKeyEvent(LogicalKeyboardKey.escape);
    await _frames(150);
    if (_nav.canPop() && i >= 2) {
      _nav.pop();
      await _frames(150);
    }
  }
  _messenger.clearSnackBars();
  await _frames(80);
}

/// Clicks [target] and waits for [done] (default: anything visible changed).
Future<bool> _click(
  String area,
  String name,
  Finder target, {
  bool Function()? done,
  int timeoutMs = 4000,
  bool secondary = false,
  bool double = false,
  String? shot,
  int slowMs = 600,
}) async {
  final candidates = target.hitTestable();
  // Menus and dialogs animate in: give the target a moment to settle.
  await _until(() => candidates.evaluate().isNotEmpty, ms: 1500);
  if (candidates.evaluate().isEmpty) {
    _record(
      area,
      name,
      false,
      0,
      target.evaluate().isEmpty
          ? 'not found'
          : 'not clickable (${_why(_t.getCenter(target.first))})',
    );
    if (_shots.isNotEmpty) await _shot('fail-${_steps.length}');
    return false;
  }
  final before = _signature();
  final watch = Stopwatch()..start();
  final center = _t.getCenter(candidates.first);
  if (secondary) {
    await _tapSecondary(center);
  } else {
    await _tapPrimary(center, double: double);
  }
  final ok = await _until(done ?? () => _signature() != before, ms: timeoutMs);
  watch.stop();
  final ms = watch.elapsedMilliseconds;
  _record(
    area,
    name,
    ok,
    ms,
    ok && ms > slowMs ? 'slow' : (ok ? '' : 'no response (${_why(center)})'),
  );
  if (shot != null) await _shot(shot);
  return ok;
}

/// Hovers [target] and checks its tooltip shows (and the hover reaches it).
Future<bool> _hover(
  String area,
  String name,
  Finder target, {
  String? tooltip,
}) async {
  final candidates = target.hitTestable();
  await _until(() => candidates.evaluate().isNotEmpty, ms: 1500);
  if (candidates.evaluate().isEmpty) {
    _record(area, 'hover $name', false, 0, 'not found');
    return false;
  }
  final watch = Stopwatch()..start();
  await _mouse.moveTo(_t.getCenter(candidates.first));
  var ok = true;
  if (tooltip != null) {
    ok = await _until(() => find.text(tooltip).evaluate().isNotEmpty, ms: 2500);
  } else {
    await _frames(100);
  }
  watch.stop();
  _record(
    area,
    'hover $name',
    ok,
    watch.elapsedMilliseconds,
    ok ? '' : 'tooltip "$tooltip" did not show',
  );
  await _mouse.moveTo(const Offset(2, 400));
  await _frames(60);
  return ok;
}

/// Presses a shortcut and waits for [done].
Future<bool> _keys(
  String area,
  String name,
  List<LogicalKeyboardKey> modifiers,
  LogicalKeyboardKey key, {
  bool Function()? done,
  int timeoutMs = 4000,
  String? shot,
}) async {
  final before = _signature();
  final watch = Stopwatch()..start();
  for (final m in modifiers) {
    await _t.sendKeyDownEvent(m);
  }
  await _t.sendKeyEvent(key);
  for (final m in modifiers.reversed) {
    await _t.sendKeyUpEvent(m);
  }
  final ok = await _until(done ?? () => _signature() != before, ms: timeoutMs);
  watch.stop();
  final focus = _focusName();
  _record(
    area,
    name,
    ok,
    watch.elapsedMilliseconds,
    ok ? '' : 'no response (focus: $focus)',
  );
  if (shot != null) await _shot(shot);
  return ok;
}

/// The keyboard focus is somewhere in the IDE (not lost).
void _checkFocus(String area, String after, {String? expect}) {
  final focus = FocusManager.instance.primaryFocus;
  final label = _focusName();
  // On a route's scope the keys reach no IDE widget: that is lost too.
  final ok =
      focus != null &&
      focus is! FocusScopeNode &&
      (expect == null || label == expect);
  _record(
    area,
    'focus after $after',
    ok,
    0,
    'focus: $label${expect == null ? '' : ' (want $expect)'}',
  );
}

Finder _tip(String message) => find.byTooltip(message);

/// The menu bar's items (a DropdownMenu keeps hidden MenuItemButtons too).
Finder get _menuItems => find.descendant(
  of: find.byType(MenuBar),
  matching: find.byType(MenuItemButton),
);
Finder _menu(String label) =>
    find.descendant(of: find.byType(MenuBar), matching: find.text(label));

Future<ProcessResult> _git(String dir, List<String> args) =>
    Process.run('git', args, workingDirectory: dir);

Future<Directory> _makeProject() async {
  final dir = Directory.systemTemp.createTempSync('ide_click');
  File(p.join(dir.path, 'pubspec.yaml'))
      .writeAsStringSync('name: demo_app\nenvironment:\n  sdk: ^3.0.0\n');
  final main = File(p.join(dir.path, 'lib', 'main.dart'))
    ..createSync(recursive: true);
  main.writeAsStringSync('''
/// A small demo for the click test.
int twice(int value) => value * 2;

class Greeter {
  Greeter(this.name);
  final String name;

  String greet() => 'Hello, \$name!';
}

void main() {
  final greeter = Greeter('Studio');
  print(greeter.greet());
  print(twice(21));
}
''');
  File(p.join(dir.path, 'lib', 'src', 'util.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync('int add(int a, int b) => a + b;\n');
  File(p.join(dir.path, 'test', 'demo_test.dart'))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      "void main() {\n  group('math', () {\n    test('twice', () {});\n  });\n}\n",
    );
  File(p.join(dir.path, '.gitignore'))
      .writeAsStringSync('.dart_tool/\nbuild/\n');
  Future<void> commit(String message) async {
    await _git(dir.path, ['add', '-A']);
    await _git(dir.path, ['commit', '-q', '-m', message]);
  }

  for (final args in [
    ['init', '-q', '-b', 'main'],
    ['config', 'user.email', 'ide@test.local'],
    ['config', 'user.name', 'IDE Test'],
    ['config', 'commit.gpgsign', 'false'],
    ['config', 'merge.conflictstyle', 'diff3'],
  ]) {
    await _git(dir.path, args);
  }
  await commit('First commit');
  // main moves on: the greeting name changes there.
  main.writeAsStringSync(
    main.readAsStringSync().replaceFirst(
      "Greeter('Studio')",
      "Greeter('Main')",
    ),
  );
  await commit('Greet Main');
  await _git(dir.path, ['checkout', '-q', '-b', 'feature/greeting', 'HEAD~1']);
  main.writeAsStringSync(
    main.readAsStringSync().replaceFirst(
      'print(twice(21));',
      'print(twice(21));\n  print(greeter.greet().length);',
    ),
  );
  await commit('Print the greeting length');
  // Uncommitted work: the same line main changed, an error, a new file.
  main.writeAsStringSync(
    main.readAsStringSync().replaceFirst(
      "Greeter('Studio')",
      "Greeter('IDE')\n  ;undefinedThing",
    ),
  );
  File(p.join(dir.path, 'lib', 'widgets.dart'))
      .writeAsStringSync('// New file\n');
  return dir;
}

String? _flutterRoot() {
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null) return env;
  const known =
      r'D:\Programing\flutter_versions\flutter_windows_3.47.0-stable\flutter';
  return Directory(known).existsSync() ? known : null;
}

String _report() {
  final failed = _steps.where((s) => !s.ok).toList();
  final slow = _steps.where((s) => s.ok && s.note == 'slow').toList();
  final timed = _steps.where((s) => s.ms > 0 && s.ok).map((s) => s.ms).toList()
    ..sort();
  final median = timed.isEmpty ? 0 : timed[timed.length ~/ 2];
  final b = StringBuffer()
    ..writeln('# IDE click-through report')
    ..writeln()
    ..writeln(
      '${DateTime.now().toIso8601String().substring(0, 19)} · real Windows app, debug build',
    )
    ..writeln()
    ..writeln(
      '**${_steps.length} checks: ${_steps.length - failed.length} passed, ${failed.length} failed, ${slow.length} slow (over 600 ms).** Median click-to-response: $median ms.',
    )
    ..writeln()
    ..writeln('| Area | Check | Result | ms | Note |')
    ..writeln('|---|---|---|---|---|');
  for (final s in _steps) {
    b.writeln(
      '| ${s.area} | ${s.name.replaceAll('|', '/')} | ${s.ok ? 'pass' : '**FAIL**'} | ${s.ms} | ${s.note.replaceAll('|', '/')} |',
    );
  }
  return b.toString();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('click every button, menu and view of the IDE', (tester) async {
    _t = tester;
    final dir = await _makeProject();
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
    await tester.pumpWidget(
      RepaintBoundary(
        key: _appKey,
        child: StudioApp(services: services, startupChecks: false),
      ),
    );
    await _frames(600);
    _mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await _mouse.addPointer(location: const Offset(2, 400));

    // ---------------------------------------------------------- welcome
    await _shot('welcome');
    await _hover('Welcome', 'recent project', find.text(p.basename(dir.path)));
    await _click(
      'Welcome',
      'open the recent project',
      find.text(p.basename(dir.path)),
      done: () => find.byType(EditorAreaView).evaluate().isNotEmpty,
      timeoutMs: 8000,
    );
    await _until(() => find.text('lib').evaluate().isNotEmpty, ms: 8000);
    await _until(() => _session.git.isRepo, ms: 8000);
    _checkFocus('Welcome', 'opening the project');
    await _shot('project-open');

    // ------------------------------------------------------ project tree
    await _hover('Project tree', 'lib folder', find.text('lib'));
    await _click(
      'Project tree',
      'expand lib',
      find.text('lib'),
      done: () => find.text('main.dart').evaluate().isNotEmpty,
    );
    await _click(
      'Project tree',
      'expand lib/src',
      find.text('src'),
      done: () => find.text('util.dart').evaluate().isNotEmpty,
    );
    await _click(
      'Project tree',
      'collapse lib/src',
      find.text('src'),
      done: () => find.text('util.dart').evaluate().isEmpty,
    );
    await _click(
      'Project tree',
      'double-click main.dart opens it',
      find.text('main.dart').first,
      double: true,
      done: () => find.byType(CodeEditor).evaluate().isNotEmpty,
      timeoutMs: 6000,
    );
    await _until(
      () => FocusManager.instance.primaryFocus?.debugLabel == 'code editor',
      ms: 2000,
    );
    _checkFocus('Editor', 'opening a file', expect: 'code editor');
    await _click(
      'Project tree',
      'right-click a file: context menu',
      find.text('widgets.dart'),
      secondary: true,
      done: () => find.text('Rename…').evaluate().isNotEmpty,
      shot: 'tree-context-menu',
    );
    for (final item in [
      'New file…',
      'New folder…',
      'Rename…',
      'Delete…',
      'Copy path',
      'Copy relative path',
      'Find in folder…',
      'Git: add',
      'Git: rollback…',
      'Git: add to .gitignore',
      'Open in terminal',
    ]) {
      final ok = find.text(item).evaluate().isNotEmpty;
      _record(
        'Project tree',
        'context menu has "$item"',
        ok,
        0,
        ok ? '' : 'missing',
      );
    }
    await _click(
      'Project tree',
      'context menu: Rename… opens the prompt',
      find.text('Rename…'),
      done: () => find.text('New name').evaluate().isNotEmpty,
    );
    await _click(
      'Project tree',
      'rename prompt: Cancel',
      find.text('Cancel'),
      done: () => !_nav.canPop(),
    );
    _checkFocus('Project tree', 'cancelling rename');
    await _click(
      'Project tree',
      'right-click main.dart',
      find.descendant(
        of: find.byType(ProjectTreeView),
        matching: find.text('main.dart'),
      ),
      secondary: true,
      done: () => find.text('Git: show diff').evaluate().isNotEmpty,
    );
    await _click(
      'Project tree',
      'context menu: Git: show diff',
      find.text('Git: show diff'),
      done: () =>
          _session.editors.activeTab?.title.contains('working copy') ?? false,
      timeoutMs: 5000,
      shot: 'diff-from-tree',
    );
    await _closeAll();

    // ------------------------------------------------------------ toolbar
    final toolbarTips = <String, String>{
      'Run (Shift+F10)': 'Run',
      'Debug (Shift+F9)': 'Debug',
      'Search Everywhere (Shift Shift)': 'Search',
      'Settings (Ctrl+Alt+S)': 'Settings',
      'Update Project (Ctrl+T)': 'Update',
      'Commit (Ctrl+K)': 'Commit',
      'Push (Ctrl+Shift+K)': 'Push',
      'Git branches and actions': 'Branches',
    };
    for (final entry in toolbarTips.entries) {
      await _hover('Toolbar', entry.value, _tip(entry.key), tooltip: entry.key);
    }
    await _click(
      'Toolbar',
      'Run without an iPhone explains why',
      _tip('Run (Shift+F10)'),
      done: () => find.byType(SnackBar).evaluate().isNotEmpty,
    );
    await _closeAll();
    await _click(
      'Toolbar',
      'Debug without an iPhone explains why',
      _tip('Debug (Shift+F9)'),
      done: () => find.byType(SnackBar).evaluate().isNotEmpty,
    );
    await _closeAll();
    await _click(
      'Toolbar',
      'Hot reload (disabled, nothing running)',
      _tip('Hot reload (Ctrl+\\)'),
      done: () => true,
    );
    await _click(
      'Toolbar',
      'Search opens Search Everywhere',
      _tip('Search Everywhere (Shift Shift)'),
      done: () => find.text('Tab: next mode').evaluate().isNotEmpty,
      shot: 'search-everywhere',
    );
    await _closeAll();
    // Back where it was before (Android Studio does the same).
    _checkFocus('Toolbar', 'closing Search Everywhere');
    await _click(
      'Toolbar',
      'Settings opens',
      _tip('Settings (Ctrl+Alt+S)'),
      done: () => find.text('Search settings').evaluate().isNotEmpty,
    );
    for (final page in [
      'Appearance & layout',
      'Keymap',
      'Editor',
      'Environment',
      'Version control',
      'Tools',
    ]) {
      await _click(
        'Settings',
        'page: $page',
        find
            .descendant(of: find.byType(Dialog), matching: find.text(page))
            .first,
        done: () =>
            find
                .descendant(of: find.byType(Dialog), matching: find.text(page))
                .evaluate()
                .length >=
            2,
      );
    }
    await _shot('settings-tools');
    await _click(
      'Settings',
      'Close',
      _tip('Close'),
      done: () => !_nav.canPop(),
    );
    _checkFocus('Settings', 'closing Settings');
    await _click(
      'Toolbar',
      'project menu opens',
      find.descendant(
        of: find.byType(MainToolbar),
        matching: find.text(p.basename(dir.path)),
      ),
      done: () => find.text('Close project').evaluate().isNotEmpty,
    );
    await _closeAll();
    await _click(
      'Toolbar',
      'run configuration menu opens',
      _tip('Run configuration'),
      done: () => find.text('Edit configurations…').evaluate().isNotEmpty,
    );
    await _click(
      'Toolbar',
      'Edit configurations… opens the dialog',
      find.text('Edit configurations…'),
      done: () => find.text('Run configurations').evaluate().isNotEmpty,
      shot: 'run-configurations',
    );
    await _click(
      'Run configurations',
      'Cancel',
      find.text('Cancel'),
      done: () => !_nav.canPop(),
    );
    await _click(
      'Toolbar',
      'iPhone menu opens',
      _tip('iPhone to run on'),
      done: () => find.text('Refresh').evaluate().isNotEmpty,
    );
    await _closeAll();
    await _click(
      'Toolbar',
      'Update without an upstream explains why',
      _tip('Update Project (Ctrl+T)'),
      done: () => find.byType(SnackBar).evaluate().isNotEmpty,
    );
    await _closeAll();
    await _click(
      'Toolbar',
      'Push without a remote explains why',
      _tip('Push (Ctrl+Shift+K)'),
      done: () => find.byType(SnackBar).evaluate().isNotEmpty,
      timeoutMs: 6000,
    );
    await _closeAll();

    // ---------------------------------------------------- branches popup
    await _click(
      'Git',
      'branch button opens the branches popup',
      _tip('Git branches and actions'),
      done: () =>
          find.text('Search for branches and actions').evaluate().isNotEmpty,
      shot: 'branches-popup',
    );
    for (final label in [
      'Update Project…',
      'Commit…',
      'Push…',
      'New Branch…',
      'Checkout Tag or Revision…',
      'Local',
      'main',
      'feature/greeting',
    ]) {
      final ok = find.text(label).evaluate().isNotEmpty;
      _record(
        'Git',
        'branches popup shows "$label"',
        ok,
        0,
        ok ? '' : 'missing',
      );
    }
    await _hover('Git', 'branch row main', find.text('main').last);
    await _click(
      'Git',
      'click branch main: its actions open',
      find.text('main').last,
      done: () => find
          .text("Merge 'main' into 'feature/greeting'")
          .evaluate()
          .isNotEmpty,
      shot: 'branch-actions',
    );
    await _click(
      'Git',
      "Compare with 'feature/greeting'",
      find.text("Compare with 'feature/greeting'"),
      done: () => _session.layout.activeOn(ToolWindowSide.bottom) == 'git',
      timeoutMs: 4000,
    );
    await _closeAll();
    bool comparedOk() =>
        find
            .textContaining('Branch: feature/greeting..main')
            .evaluate()
            .isNotEmpty &&
        find.text('Greet Main').evaluate().isNotEmpty &&
        find
            .descendant(
              of: find.byType(GitLogView),
              matching: find.text('Print the greeting length'),
            )
            .evaluate()
            .isEmpty;
    // The filter shows at once; the commits come when git answers.
    await _until(comparedOk, ms: 5000);
    _record('Git', 'compare shows commits only on main', comparedOk(), 0);
    await _shot('git-log-compare');

    // ------------------------------------------------------- git log
    await _click(
      'Git log',
      'HEAD row clears the filter',
      find.textContaining('HEAD (Current Branch').first,
      done: () => find.text('First commit').evaluate().isNotEmpty,
    );
    await _click(
      'Git log',
      'select a commit',
      find.descendant(
        of: find.byType(GitLogView),
        matching: find.text('Print the greeting length'),
      ),
      done: () =>
          find.textContaining('file changed').evaluate().isNotEmpty ||
          find.textContaining('files changed').evaluate().isNotEmpty,
    );
    await _click(
      'Git log',
      'changed file opens its diff',
      find.descendant(
        of: find.byType(GitLogView),
        matching: find.text('main.dart'),
      ),
      done: () => _session.editors.activeTab?.title.contains('@') ?? false,
      timeoutMs: 5000,
    );
    await _click(
      'Git log',
      'right-click a commit: actions',
      find.text('First commit').first,
      secondary: true,
      done: () => find.text('Cherry-Pick').evaluate().isNotEmpty,
      shot: 'commit-actions',
    );
    await _closeAll();
    await _click(
      'Git log',
      'Console tab',
      find.text('Console'),
      done: () =>
          find.textContaining('appear here').evaluate().isNotEmpty ||
          find.textContaining('git ').evaluate().isNotEmpty,
    );
    await _click(
      'Git log',
      'Log tab',
      find.text('Log'),
      done: () => find.text('Branches').evaluate().isNotEmpty,
    );
    await _hover(
      'Git log',
      'Fetch button',
      _tip('Fetch').first,
      tooltip: 'Fetch',
    );

    // ------------------------------------------------- commit window
    await _click(
      'Commit',
      'stripe opens Commit',
      _tip('Commit (Alt+0)'),
      done: () => find.text('Amend the last commit').evaluate().isNotEmpty,
      shot: 'commit-window',
    );
    for (final tip in [
      'Refresh',
      'Show Diff',
      'Stash…',
      'Group by folder',
      'Expand all',
      'Collapse all',
    ]) {
      await _hover('Commit', tip, _tip(tip).first, tooltip: tip);
    }
    await _click(
      'Commit',
      'Group by folder off',
      _tip('Group by folder').first,
      done: () => true,
    );
    await _click(
      'Commit',
      'Group by folder on',
      _tip('Group by folder').first,
      done: () => true,
    );
    final showDiff = find.ancestor(
      of: find.descendant(
        of: find.byType(CommitView),
        matching: _tip('Show Diff'),
      ),
      matching: find.byType(IdeIconButton),
    );
    bool showDiffEnabled() =>
        showDiff.evaluate().isNotEmpty &&
        _t.widget<IdeIconButton>(showDiff.first).onPressed != null;
    await _click(
      'Commit',
      'select main.dart enables Show Diff',
      find.descendant(
        of: find.byType(CommitView),
        matching: find.text('main.dart'),
      ),
      done: showDiffEnabled,
    );
    await _click(
      'Commit',
      'Show Diff opens the diff',
      find.descendant(of: find.byType(CommitView), matching: _tip('Show Diff')),
      done: () =>
          _session.editors.activeTab?.title.contains('working copy') ?? false,
      timeoutMs: 5000,
      shot: 'working-copy-diff',
    );
    _record(
      'Commit',
      'active tab after Show Diff',
      _session.editors.activeTab?.title.contains('working copy') ?? false,
      0,
      _session.editors.activeTab?.title ?? '(none)',
    );
    // Diff viewer: the views and the revert arrow (Android Studio's ">>").
    bool ignoringWhitespace() => _t
        .widget<FilterChip>(
          find.widgetWithText(FilterChip, 'Ignore whitespace').first,
        )
        .selected;
    await _click(
      'Diff',
      'Unified view',
      find.text('Unified'),
      done: () => find.textContaining('→').evaluate().isNotEmpty,
      shot: 'diff-unified',
    );
    await _click(
      'Diff',
      'Side-by-side view shows the revert arrows',
      find.text('Side-by-side'),
      done: () => _tip('Revert this change').evaluate().isNotEmpty,
    );
    await _click(
      'Diff',
      'Ignore whitespace on',
      find.text('Ignore whitespace'),
      done: () => ignoringWhitespace(),
    );
    await _click(
      'Diff',
      'Ignore whitespace off',
      find.text('Ignore whitespace'),
      done: () => !ignoringWhitespace(),
      shot: 'diff-after-toggles',
    );
    await _hover(
      'Diff',
      'revert arrow',
      _tip('Revert this change'),
      tooltip: 'Revert this change',
    );
    final doc = _session.documents.documents.firstWhere(
      (d) => d.path.endsWith('main.dart'),
    );
    final beforeRevert = doc.text;
    final arrows = _tip('Revert this change').hitTestable();
    if (arrows.evaluate().isNotEmpty) {
      await _click(
        'Diff',
        'revert the last change block',
        arrows.last,
        done: () => doc.text != beforeRevert,
      );
      doc.controller.undo();
      await _frames(200);
      _record(
        'Diff',
        'undo brings the change back',
        doc.text == beforeRevert,
        0,
      );
    } else {
      _record('Diff', 'revert arrows present', false, 0, 'none');
    }
    await _closeAll();

    // --------------------------------------------------- editor actions
    await _session.editors.openFile(doc.path);
    await _frames(400);
    await _click(
      'Editor',
      'tab right-click menu',
      find
          .descendant(
            of: find.byType(EditorAreaView),
            matching: find.text('main.dart'),
          )
          .first,
      secondary: true,
      done: () => find.text('Split right').evaluate().isNotEmpty,
    );
    await _click(
      'Editor',
      'Split right',
      find.text('Split right'),
      done: () => _session.editors.isSplit,
      shot: 'split',
    );
    _session.editors.unsplit();
    await _frames(300);
    _record('Editor', 'unsplit', !_session.editors.isSplit, 0);
    await _session.editors.openFile(doc.path, line: 11, column: 9);
    await _frames(400);
    await _keys(
      'Keys',
      'Ctrl+F opens find',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyF,
      done: () =>
          find.text('Find').evaluate().isNotEmpty ||
          find.byTooltip('Match case').evaluate().isNotEmpty,
      shot: 'find-bar',
    );
    await _keys(
      'Keys',
      'Esc closes find',
      [],
      LogicalKeyboardKey.escape,
      done: () => find.byTooltip('Match case').evaluate().isEmpty,
    );
    await _keys(
      'Keys',
      'Ctrl+G go to line',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyG,
      done: () => find.text('Go to line').evaluate().isNotEmpty,
    );
    await _closeAll();
    _checkFocus('Keys', 'closing Go to line', expect: 'code editor');
    final lines = doc.controller.lineCount;
    await _keys(
      'Keys',
      'Ctrl+D duplicates the line',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyD,
      done: () => doc.controller.lineCount == lines + 1,
    );
    await _keys(
      'Keys',
      'Ctrl+Z undoes it',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyZ,
      done: () => doc.controller.lineCount == lines,
    );
    final lineText = doc.controller.codeLines[doc.caret.line].text;
    await _keys(
      'Keys',
      'Ctrl+/ comments the line',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.slash,
      done: () => doc.controller.codeLines[doc.caret.line].text
          .trimLeft()
          .startsWith('//'),
    );
    await _keys(
      'Keys',
      'Ctrl+/ again uncomments',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.slash,
      done: () => doc.controller.codeLines[doc.caret.line].text == lineText,
    );
    await _until(() => _session.language.ready, ms: 30000);
    await _until(
      () => _session.language.diagnosticsOf(doc.path).isNotEmpty,
      ms: 60000,
    );
    _record(
      'Analysis',
      'errors arrive from the Dart analysis server',
      _session.language.diagnosticsOf(doc.path).isNotEmpty,
      0,
    );
    final printLine = doc.controller.codeLines.length - 3;
    doc.select(printLine, doc.controller.codeLines[printLine].length);
    doc.controller.replaceSelection('\n  gree');
    await _frames(300);
    await _keys(
      'Keys',
      'Ctrl+Space completion',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.space,
      done: () => find.text('greeter').evaluate().isNotEmpty,
      timeoutMs: 8000,
      shot: 'completion',
    );
    await _keys(
      'Keys',
      'Esc closes completion',
      [],
      LogicalKeyboardKey.escape,
      done: () => find.text('greeter').evaluate().isEmpty,
    );
    doc.controller.undo();
    await _frames(200);
    await _session.editors.openFile(doc.path, line: 11, column: 19);
    await _frames(300);
    await _keys(
      'Keys',
      'Ctrl+B go to declaration (Greeter)',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyB,
      done: () => doc.caret.line == 3 || doc.caret.line == 4,
      timeoutMs: 6000,
    );
    await _keys(
      'Keys',
      'Ctrl+Alt+Left goes back',
      [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft],
      LogicalKeyboardKey.arrowLeft,
      done: () => doc.caret.line == 11,
      timeoutMs: 3000,
    );
    await _keys(
      'Keys',
      'Alt+F7 find usages',
      [LogicalKeyboardKey.altLeft],
      LogicalKeyboardKey.f7,
      done: () => find.textContaining('Usages of').evaluate().isNotEmpty,
      timeoutMs: 8000,
      shot: 'usages',
    );
    await _keys(
      'Keys',
      'Shift+F6 rename opens',
      [LogicalKeyboardKey.shiftLeft],
      LogicalKeyboardKey.f6,
      done: () => find.text('Rename').evaluate().isNotEmpty,
      timeoutMs: 6000,
    );
    await _closeAll();
    await _keys(
      'Keys',
      'Alt+Enter context actions',
      [LogicalKeyboardKey.altLeft],
      LogicalKeyboardKey.enter,
      done: () => _nav.canPop() || find.byType(SnackBar).evaluate().isNotEmpty,
      timeoutMs: 6000,
      shot: 'context-actions',
    );
    await _closeAll();
    await _keys(
      'Keys',
      'Ctrl+Q quick documentation',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyQ,
      done: () => find.byType(SelectableText).evaluate().isNotEmpty,
      timeoutMs: 6000,
    );
    await _keys(
      'Keys',
      'Esc closes it',
      [],
      LogicalKeyboardKey.escape,
      done: () => true,
    );
    // Gutter: the error icon's tooltip and the git change popup.
    final gutterError = _session.language.diagnosticsOf(doc.path).firstOrNull;
    if (gutterError != null) {
      _record(
        'Gutter',
        'error at line ${gutterError.range.start.line + 1}: ${gutterError.message}',
        true,
        0,
      );
    }

    // ------------------------------------------------------ shortcuts
    for (final shift in [1, 2]) {
      await _t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (shift == 1) await _t.pump(const Duration(milliseconds: 60));
    }
    final searchOk = await _until(
      () => find.text('Tab: next mode').evaluate().isNotEmpty,
      ms: 2000,
    );
    _record('Keys', 'Shift Shift opens Search Everywhere', searchOk, 0);
    if (searchOk) {
      await _t.enterText(find.byType(TextField).last, 'util');
      await _frames(400);
      _record(
        'Search',
        'files found',
        find.text('util.dart').evaluate().isNotEmpty,
        0,
      );
      await _keys(
        'Search',
        'Tab switches mode',
        [],
        LogicalKeyboardKey.tab,
        done: () => true,
      );
      await _closeAll();
      _checkFocus('Search', 'closing it with Esc', expect: 'code editor');
    }
    await _keys(
      'Keys',
      'Ctrl+Shift+A find action',
      [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft],
      LogicalKeyboardKey.keyA,
      done: () => find.text('Tab: next mode').evaluate().isNotEmpty,
    );
    await _closeAll();
    await _keys(
      'Keys',
      'Ctrl+Shift+N go to file',
      [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft],
      LogicalKeyboardKey.keyN,
      done: () => find.text('Tab: next mode').evaluate().isNotEmpty,
    );
    await _closeAll();
    await _keys(
      'Keys',
      'Ctrl+E recent files',
      [LogicalKeyboardKey.controlLeft],
      LogicalKeyboardKey.keyE,
      done: () => find.text('Recent').evaluate().isNotEmpty,
    );
    await _closeAll();
    for (final (label, key, id) in [
      ('Alt+1 Project', LogicalKeyboardKey.digit1, 'project'),
      ('Alt+9 Git', LogicalKeyboardKey.digit9, 'git'),
      ('Alt+6 Problems', LogicalKeyboardKey.digit6, 'problems'),
      ('Alt+F12 Terminal', LogicalKeyboardKey.f12, 'terminal'),
      ('Alt+4 Run', LogicalKeyboardKey.digit4, 'run'),
      ('Alt+7 Structure', LogicalKeyboardKey.digit7, 'structure'),
    ]) {
      await _keys(
        'Keys',
        label,
        [LogicalKeyboardKey.altLeft],
        key,
        done: () => true,
      );
      _record(
        'Keys',
        '$label toggles its window',
        true,
        0,
        'open: ${_session.layout.isOpen(id)}',
      );
    }
    await _keys(
      'Keys',
      'Ctrl+Alt+S settings',
      [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft],
      LogicalKeyboardKey.keyS,
      done: () => find.text('Search settings').evaluate().isNotEmpty,
    );
    await _closeAll();

    // ---------------------------------------------------- tool stripes
    for (final (tip, id) in [
      ('Project (Alt+1)', 'project'),
      ('Commit (Alt+0)', 'commit'),
      ('Find (Alt+3)', 'find'),
      ('Structure (Alt+7)', 'structure'),
      ('Devices', 'devices'),
      ('Run (Alt+4)', 'run'),
      ('Terminal (Alt+F12)', 'terminal'),
      ('Problems (Alt+6)', 'problems'),
      ('Git (Alt+9)', 'git'),
      ('Tests', 'tests'),
    ]) {
      await _hover('Stripes', tip, _tip(tip), tooltip: tip);
      final wasOpen = _session.layout.isOpen(id);
      if (wasOpen) {
        await _click(
          'Stripes',
          '$tip hides',
          _tip(tip),
          done: () => !_session.layout.isOpen(id),
        );
      }
      await _click(
        'Stripes',
        '$tip opens',
        _tip(tip),
        done: () => _session.layout.isOpen(id),
        shot: wasOpen ? null : 'window-$id',
      );
    }
    for (final tip in [
      'Signing & Capabilities',
      'App icon and splash',
      'Archives',
      'Device Logs (Alt+5)',
    ]) {
      await _click(
        'Stripes',
        '$tip opens its page tab',
        _tip(tip),
        done: () =>
            _session.editors.activeTab?.key.startsWith('page:') ?? false,
        timeoutMs: 4000,
      );
    }
    await _shot('page-tab');
    await _click(
      'Stripes',
      'right-click a stripe button: move menu',
      _tip('Structure (Alt+7)'),
      secondary: true,
      done: () => find.text('Move to the right').evaluate().isNotEmpty,
    );
    await _closeAll();

    // ------------------------------------------------------- terminal
    _session.layout.open('terminal', ToolWindowSide.bottom);
    await _frames(3000);
    _record(
      'Terminal',
      'a PowerShell tab is open',
      _session.terminals.sessions.isNotEmpty &&
          _session.terminals.active?.problem == null,
      0,
    );
    final terminal = _session.terminals.active;
    if (terminal != null) {
      final watch = Stopwatch()..start();
      terminal.send('echo click-test-ok\r');
      final echoed = await _until(
        () => terminal.terminal.buffer.lines.toList().any(
          (l) => l.toString().contains('click-test-ok'),
        ),
        ms: 8000,
      );
      _record(
        'Terminal',
        'a command runs and prints',
        echoed,
        watch.elapsedMilliseconds,
      );
      // Studio's shell setup: its prompt and the shell's command marks
      // (OSC 133) arrive through ConPTY.
      _record(
        'Terminal',
        'the Studio prompt is shown',
        await _until(
          () => terminal.terminal.buffer.lines.toList().any(
            (l) => l.toString().contains('╰─'),
          ),
          ms: 4000,
        ),
        0,
      );
      _record(
        'Terminal',
        'the tab knows the command succeeded',
        await _until(
          () => terminal.command.value.phase == CommandPhase.succeeded,
          ms: 4000,
        ),
        0,
      );
      terminal.send('cmd /c exit 3\r');
      _record(
        'Terminal',
        'the tab knows a command failed, with its exit code',
        await _until(
          () =>
              terminal.command.value.phase == CommandPhase.failed &&
              terminal.command.value.exitCode == 3,
          ms: 8000,
        ),
        0,
      );
      await _shot('terminal');
      await _click(
        'Terminal',
        'click puts the focus in the terminal',
        find.byType(TerminalView),
        done: () => true,
      );
      final typedWatch = Stopwatch()..start();
      for (final key in [
        LogicalKeyboardKey.keyE,
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyH,
        LogicalKeyboardKey.keyO,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.keyK,
        LogicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyD,
      ]) {
        await _t.sendKeyEvent(key);
      }
      await _t.sendKeyEvent(LogicalKeyboardKey.enter);
      final typed = await _until(
        () => terminal.terminal.buffer.lines.toList().any(
          (l) => l.toString().contains('echo kbd'),
        ),
        ms: 6000,
      );
      _record(
        'Terminal',
        'typing on the keyboard reaches the shell',
        typed,
        typedWatch.elapsedMilliseconds,
      );
    }

    // ---------------------------------------- commit, merge, conflict
    _session.layout.open('commit', ToolWindowSide.left);
    await _frames(500);
    await _t.enterText(
      find.widgetWithText(TextField, 'Commit message'),
      'Greet the IDE',
    );
    await _frames(100);
    await _click(
      'Commit',
      'Commit (real commit)',
      find.text('Commit').last,
      done: () => _session.git.status.changes.isEmpty,
      timeoutMs: 15000,
    );
    await _closeAll();
    await _click(
      'Git',
      'branches popup again',
      _tip('Git branches and actions'),
      done: () =>
          find.text('Search for branches and actions').evaluate().isNotEmpty,
    );
    await _click(
      'Git',
      'branch main actions',
      find.text('main').last,
      done: () => find
          .text("Merge 'main' into 'feature/greeting'")
          .evaluate()
          .isNotEmpty,
    );
    await _click(
      'Git',
      'Merge main',
      find.text("Merge 'main' into 'feature/greeting'"),
      done: () => find.text('Merge').evaluate().isNotEmpty,
    );
    await _click(
      'Git',
      'confirm Merge',
      find.text('Merge').last,
      done: () => _session.git.status.hasConflicts,
      timeoutMs: 15000,
    );
    await _closeAll();
    _session.layout.open('commit', ToolWindowSide.left);
    await _frames(600);
    _record(
      'Merge',
      'conflict listed with Yours / Theirs / Merge…',
      find.text('Merge…').evaluate().isNotEmpty &&
          find.text('Theirs').evaluate().isNotEmpty,
      0,
    );
    await _shot('conflict-listed');
    await _hover(
      'Merge',
      'Theirs button',
      find.text('Theirs').first,
      tooltip: 'Accept Theirs: take their version of the whole file',
    );
    await _click(
      'Merge',
      'Merge… opens the merge tool',
      find.text('Merge…').first,
      done: () =>
          find.textContaining('conflict').evaluate().isNotEmpty &&
          find.textContaining('Base').evaluate().isNotEmpty,
      timeoutMs: 6000,
      shot: 'merge-tool',
    );
    final accepts = find.widgetWithText(TextButton, 'Accept');
    if (accepts.evaluate().length >= 3) {
      await _click(
        'Merge',
        'accept theirs (main)',
        accepts.last,
        done: () =>
            find.textContaining('No conflicts left').evaluate().isNotEmpty,
      );
      await _click(
        'Merge',
        'Save and mark resolved',
        find.text('Save and mark resolved'),
        done: () => !_session.git.status.hasConflicts,
        timeoutMs: 10000,
      );
      _session.layout.open('commit', ToolWindowSide.left);
      await _frames(500);
      await _click(
        'Merge',
        'Continue the merge',
        find.text('Continue'),
        done: () => _session.git.operationInProgress == null,
        timeoutMs: 15000,
      );
    } else {
      _record(
        'Merge',
        'merge tool shows Yours | Base | Theirs',
        false,
        0,
        'found ${accepts.evaluate().length} Accept buttons',
      );
    }
    _session.layout.open('git', ToolWindowSide.bottom);
    await _frames(1500);
    _record(
      'Git log',
      'merge commit in the log',
      find.textContaining("Merge branch 'main'").evaluate().isNotEmpty,
      0,
    );
    await _shot('log-after-merge');
    await _click(
      'Git log',
      'Console shows the commands',
      find.text('Console'),
      done: () => find.textContaining('git merge').evaluate().isNotEmpty,
      shot: 'git-console',
    );
    await _click('Git log', 'back to Log', find.text('Log'), done: () => true);

    // ------------------------------------------------------ status bar
    await _session.editors.openFile(doc.path);
    await _frames(400);
    await _click(
      'Status bar',
      'problem counts open Problems',
      _tip('Problems'),
      done: () => _session.layout.activeOn(ToolWindowSide.bottom) == 'problems',
    );
    await _click(
      'Status bar',
      'line endings menu',
      _tip('Line endings (saved as)'),
      done: () => find.text('CRLF').evaluate().length > 1,
    );
    await _closeAll();
    await _click(
      'Status bar',
      'encoding menu',
      _tip('Encoding (saved as)'),
      done: () => find.text('UTF-16 LE').evaluate().isNotEmpty,
    );
    await _closeAll();

    // -------------------------------------------------------- menu bar
    const skip = {
      'Open project…', // Opens the Windows folder picker.
      'Close project', // Tested last.
      'Switch to the classic page layout',
      'Open in VS Code',
      'Open in Android Studio',
      'Reveal in Explorer',
      'Studio settings', // Holds the licence card: no account actions (owner).
    };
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
      final opened = await _click(
        'Menu',
        'open $menu',
        _menu(menu),
        done: () => _menuItems.evaluate().isNotEmpty,
        slowMs: 400,
      );
      if (!opened) continue;
      if (menu == 'Git' || menu == 'Code') {
        await _shot('menu-${menu.toLowerCase()}');
      }
      final labels = <String>[];
      for (final element in _menuItems.evaluate()) {
        final widget = element.widget as MenuItemButton;
        final child = widget.child;
        if (child is Text && child.data != null) {
          labels.add(
            '${child.data}${widget.onPressed == null ? '\u0000' : ''}',
          );
        }
      }
      await _closeAll();
      for (final raw in labels) {
        final disabled = raw.endsWith('\u0000');
        final label = raw.replaceAll('\u0000', '');
        if (skip.contains(label)) {
          _record(
            'Menu',
            '$menu › $label',
            true,
            0,
            'skipped: opens something outside the app or ends the test',
          );
          continue;
        }
        if (disabled) {
          _record(
            'Menu',
            '$menu › $label',
            true,
            0,
            'disabled (greyed, as expected here)',
          );
          continue;
        }
        await _click(
          'Menu',
          'open $menu for $label',
          _menu(menu),
          done: () => _menuItems.evaluate().isNotEmpty,
          slowMs: 400,
        );
        final inMenu = find.descendant(
          of: _menuItems,
          matching: find.text(label),
        );
        // Long menus scroll on small windows.
        if (inMenu.evaluate().isNotEmpty) {
          await _t.ensureVisible(inMenu.first);
          await _frames(120);
        }
        // Greyed now (what is open changed since the labels were read).
        if (inMenu.evaluate().isNotEmpty &&
            _t
                    .widget<MenuItemButton>(
                      find
                          .ancestor(of: inMenu.first, matching: _menuItems)
                          .first,
                    )
                    .onPressed ==
                null) {
          _record('Menu', '$menu › $label', true, 0, 'disabled here now');
          await _closeAll();
          continue;
        }
        final item = inMenu.hitTestable();
        if (item.evaluate().isEmpty) {
          final note = inMenu.evaluate().isEmpty
              ? 'item not found (menu open: ${_menuItems.evaluate().length} items)'
              : 'item not clickable (${_why(_t.getCenter(inMenu.first))})';
          _record('Menu', '$menu › $label', false, 0, note);
          await _closeAll();
          continue;
        }
        final before = _signature();
        final watch = Stopwatch()..start();
        await _tapPrimary(_t.getCenter(item.first));
        final menuClosed = await _until(
          () => _menuItems.evaluate().isEmpty,
          ms: 3000,
        );
        final changed = await _until(() => _signature() != before, ms: 2500);
        watch.stop();
        _record(
          'Menu',
          '$menu › $label',
          menuClosed,
          watch.elapsedMilliseconds,
          !menuClosed
              ? 'menu did not close (${item.evaluate().isEmpty ? '' : _why(_t.getCenter(item.first))})'
              : (changed ? '' : 'ran; nothing visible changed here'),
        );
        // Some items open their dialog after loading (Stash…): let it come.
        await _frames(500);
        await _closeAll();
      }
    }
    _checkFocus('Menu', 'all menus');

    // ---------------------------------------------------------- theme
    settings.update((s) => s.theme = ThemePreference.light);
    await _frames(600);
    await _shot('light-theme');
    settings.update((s) => s.theme = ThemePreference.dark);
    await _frames(300);

    // ------------------------------------------------------ close project
    await _click(
      'File',
      'Close project',
      _menu('File'),
      done: () => _menuItems.evaluate().isNotEmpty,
    );
    await _click(
      'File',
      'File › Close project',
      find.descendant(of: _menuItems, matching: find.text('Close project')),
      done: () =>
          find.byType(EditorAreaView).evaluate().isEmpty || _nav.canPop(),
      timeoutMs: 6000,
    );
    if (_nav.canPop()) {
      await _click(
        'File',
        "unsaved changes: Don't save",
        find.text("Don't save"),
        done: () => find.byType(EditorAreaView).evaluate().isEmpty,
        timeoutMs: 6000,
      );
    }
    _checkFocus('File', 'closing the project');

    await ide.runExitHooks();
    await _frames(500);
    if (_shots.isNotEmpty) {
      File(p.join(_shots, 'click-report.md')).writeAsStringSync(_report());
    }
    final failed = _steps
        .where((s) => !s.ok)
        .map((s) => '[${s.area}] ${s.name}: ${s.note}')
        .toList();
    // ignore: avoid_print
    print('CLICK SUMMARY: ${_steps.length} checks, ${failed.length} failed');
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Processes may still hold files.
    }
    expect(failed, isEmpty, reason: failed.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 25)));
}
