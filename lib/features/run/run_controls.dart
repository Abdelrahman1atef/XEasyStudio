import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/run/run_configuration.dart';
import '../../src/state/job.dart';
import '../../src/workbench/layout_state.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Run, Debug, Hot reload, Hot restart and Stop from the toolbar
/// (spec 044 §3.8). They start the same xcross jobs as Build & Run: no new
/// build logic, and the Pro gate and engine guard still apply in JobCenter.
class RunControls {
  RunControls._();

  /// The toolbar's current run, per project.
  static final Expando<Job> _current = Expando();

  static Job? currentRun(ProjectSession session) {
    final job = _current[session];
    return job != null && job.isRunning ? job : null;
  }

  static BuildMode _modeOf(RunMode mode) => switch (mode) {
    RunMode.debug => BuildMode.debug,
    RunMode.profile => BuildMode.profile,
    RunMode.release => BuildMode.release,
  };

  /// Why Run cannot start now, or `null`.
  static String? runProblem(BuildContext context, ProjectSession session) {
    final services = Services.of(context);
    if (!session.trusted) return ProjectSession.safeModeReason;
    if (services.devices.selected == null) {
      return 'Plug in an iPhone and choose it in the toolbar.';
    }
    if (session.runConfigs.selected == null) {
      return 'No run configuration: add one with Edit configurations.';
    }
    return null;
  }

  /// Runs the selected configuration on the selected iPhone. [debug] runs in
  /// debug mode whatever the configuration says.
  static Future<void> run(
    BuildContext context,
    ProjectSession session, {
    bool debug = false,
  }) async {
    final problem = runProblem(context, session);
    if (problem != null) {
      showIdeNotice(context, problem);
      return;
    }
    final services = Services.of(context);
    final config = session.runConfigs.selected!;
    final device = services.devices.selected!;
    final previous = currentRun(session);
    if (previous != null) await previous.cancel();
    await session.documents.saveAll();
    final mode = debug ? RunMode.debug : config.mode;
    final job = services.jobs.run(
      '${debug ? 'Debug' : 'Run'} ${config.name} on ${device.name}',
      [
        ...XcrossCommands.run(mode: _modeOf(mode), udid: device.udid),
        ...config.flutterArgs(),
      ],
      workingDirectory: session.root,
      structured: true,
      environment: services.ide.environment.projectEnvironment(session.root),
    );
    _current[session] = job;
    session.runSelection.value = job;
    session.layout.open('run', ToolWindowSide.bottom);
  }

  static void hotReload(BuildContext context, ProjectSession session) =>
      _send(context, session, 'r', 'Hot reload');

  static void hotRestart(BuildContext context, ProjectSession session) =>
      _send(context, session, 'R', 'Hot restart');

  static void _send(
    BuildContext context,
    ProjectSession session,
    String key,
    String what,
  ) {
    final job = currentRun(session);
    if (job == null) {
      showIdeNotice(context, '$what needs a running app: press Run first.');
      return;
    }
    unawaited(session.documents.saveAll().then((_) => job.send(key)));
  }

  static Future<void> stop(ProjectSession session) async =>
      currentRun(session)?.cancel();

  /// The DevTools (or VM service) address `flutter run` printed, if any.
  static String? devToolsUrl(ProjectSession session) {
    final job = currentRun(session);
    if (job == null) return null;
    final pattern = RegExp(r'(https?://127\.0\.0\.1:\d+/\S*)');
    String? vm;
    for (final line in job.lines.reversed) {
      final text = line.text;
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      if (text.contains('DevTools')) return match[1];
      if (text.contains('VM Service') || text.contains('Observatory')) {
        vm ??= match[1];
      }
    }
    return vm;
  }
}
