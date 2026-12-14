import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../src/run/run_configuration.dart';
import '../../src/run/task_runner.dart';
import '../../src/run/tasks.dart';
import '../../src/run/test_runner.dart';
import '../../src/workbench/layout_state.dart';
import '../editor/editor_ops.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Starting tasks, tests and external tools (spec 044 §3.6). Everything
/// runs in the project folder with the project environment; output goes
/// to the Run (or Tests) tool window. Safe mode runs nothing (§4.4).

bool _allowed(BuildContext context, ProjectSession session) {
  if (session.trusted) return true;
  showIdeNotice(context, ProjectSession.safeModeReason);
  return false;
}

String? _executableFor(
  BuildContext context,
  ProjectSession session,
  TaskProgram program,
  String? executable,
) {
  final env = session.ide.environment;
  final resolved = switch (program) {
    TaskProgram.flutter => env.flutterCommand,
    TaskProgram.dart => env.dartExecutable,
    TaskProgram.program => executable,
  };
  if (resolved == null || resolved.isEmpty) {
    showIdeNotice(
      context,
      program == TaskProgram.program
          ? 'This tool has no program set.'
          : 'No Flutter SDK found. Choose it in Settings → Environment.',
    );
  }
  return resolved;
}

TaskRun? _start(
  BuildContext context,
  ProjectSession session, {
  required String title,
  required String executable,
  required List<String> arguments,
  String? workingDirectory,
  bool echoStdout = true,
}) {
  final run = session.ide.tasks.start(
    title: title,
    executable: executable,
    arguments: arguments,
    workingDirectory: workingDirectory ?? session.root,
    environment: session.ide.environment.buildEnvironment(
      projectRoot: session.root,
    ),
    secrets: session.ide.environment.secretValues(session.root),
    echoStdout: echoStdout,
  );
  session.runSelection.value = run;
  session.layout.open('run', ToolWindowSide.bottom);
  return run;
}

/// Runs a task (built-in or found in the project).
TaskRun? runTask(
  BuildContext context,
  ProjectSession session,
  TaskDefinition task,
) {
  if (!_allowed(context, session)) return null;
  final exe = _executableFor(context, session, task.program, task.executable);
  if (exe == null) return null;
  final run = _start(
    context,
    session,
    title: task.title,
    executable: exe,
    arguments: task.arguments,
    workingDirectory: task.workingDirectory == null
        ? null
        : p.join(session.root, task.workingDirectory),
  );
  if (run != null && task.id.startsWith('pub.')) {
    // New packages: package: links and the analysis server need a refresh.
    unawaited(run.done.then((_) => session.links.reset()));
  }
  return run;
}

/// `flutter pub <command>` from the pubspec banner and the Tools menu.
TaskRun? runPubCommand(
  BuildContext context,
  ProjectSession session,
  String command,
) {
  final task = builtInTasks.firstWhere((t) => t.id == 'pub.$command');
  return runTask(context, session, task);
}

/// Runs tests with `flutter test --machine` and fills the Tests tool window.
/// [path] limits to one file, [name] to one test or group.
Future<void> runTests(
  BuildContext context,
  ProjectSession session, {
  String? path,
  String? name,
  List<String> names = const [],
}) async {
  if (!_allowed(context, session)) return;
  final exe = _executableFor(context, session, TaskProgram.flutter, null);
  if (exe == null) return;
  if (session.editors.activeDocument case final doc? when doc.dirty) {
    await session.documents.save(doc);
  }
  if (!context.mounted) return;
  final testSession = TestSession();
  final relative = path == null ? null : p.relative(path, from: session.root);
  final title = name != null
      ? 'Test: $name'
      : (relative != null ? 'Tests in ${p.basename(relative)}' : 'All tests');
  final run = _start(
    context,
    session,
    title: title,
    executable: exe,
    arguments: [
      'test',
      '--machine',
      ?relative,
      if (name != null) ...['--plain-name', name],
      for (final n in names) ...['--plain-name', n],
    ],
    echoStdout: false,
  );
  if (run == null) return;
  session.tests.value = testSession;
  final sub = run.stdoutLines.listen(testSession.addLine);
  session.layout.open('tests', ToolWindowSide.bottom);
  unawaited(
    run.done.then((_) {
      sub.cancel();
      if (!testSession.finished) testSession.markStopped();
    }),
  );
}

/// Reruns the tests that failed in the last run.
Future<void> rerunFailedTests(
  BuildContext context,
  ProjectSession session,
) async {
  final last = session.tests.value;
  if (last == null) return;
  final failed = last.failedTests;
  if (failed.isEmpty) {
    showIdeNotice(context, 'No failed tests to rerun.');
    return;
  }
  final paths = failed.map((t) => t.suitePath).whereType<String>().toSet();
  await runTests(
    context,
    session,
    path: paths.length == 1 ? p.join(session.root, paths.single) : null,
    names: [for (final t in failed) t.name],
  );
}

/// Runs a user-defined external tool with its macros expanded.
TaskRun? runExternalTool(
  BuildContext context,
  ProjectSession session,
  ExternalTool tool,
) {
  if (!_allowed(context, session)) return null;
  final doc = session.editors.activeDocument;
  final caret = doc?.caret;
  final macros = MacroContext(
    projectDir: session.root,
    filePath: doc?.path,
    selectedText: doc?.controller.selectedText,
    line: caret == null ? null : caret.line + 1,
    column: caret == null ? null : caret.column + 1,
  );
  final program = expandMacros(tool.program, macros).trim();
  if (program.isEmpty) {
    showIdeNotice(context, 'This tool has no program set.');
    return null;
  }
  final workingDirectory = expandMacros(tool.workingDirectory, macros).trim();
  return _start(
    context,
    session,
    title: tool.name,
    executable: program,
    arguments: splitArguments(expandMacros(tool.arguments, macros)),
    workingDirectory: workingDirectory.isEmpty
        ? session.root
        : workingDirectory,
  );
}

/// The external tools saved in Settings.
List<ExternalTool> externalToolsOf(ProjectSession session) => [
  for (final json in session.ide.settings.externalTools)
    ExternalTool.fromJson(json),
];

/// The word at the caret, for "Search on the web"-style tools.
String? currentWord(ProjectSession session) {
  final doc = session.editors.activeDocument;
  return doc == null ? null : wordAtCaret(doc)?.word;
}

/// Opens the project in VS Code or Android Studio (spec 044 §3.6).
Future<void> openInOtherIde(
  BuildContext context,
  ProjectSession session, {
  required bool vsCode,
}) async {
  final env = session.ide.environment;
  final exe = vsCode ? env.vsCode : env.androidStudio;
  if (exe == null) {
    showIdeNotice(
      context,
      vsCode
          ? 'VS Code was not found on PATH.'
          : 'Android Studio was not found in its usual folders.',
    );
    return;
  }
  try {
    final process = await session.ide.launcher.start(exe, [
      session.root,
    ], workingDirectory: session.root);
    process.stdout.listen((_) {}, onError: (Object _) {});
    process.stderr.listen((_) {}, onError: (Object _) {});
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, 'Could not start it: $e');
  }
}
