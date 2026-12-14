import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/run/output_links.dart';
import '../../src/run/task_runner.dart';
import '../../src/state/job.dart';
import '../common/job_views.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Opens a `file:line:col` link from tool output in the editor (Run,
/// Terminal).
Future<void> openOutputLink(
  BuildContext context,
  ProjectSession session,
  OutputLink link,
) async {
  final path = session.links.resolve(link.target);
  if (path == null) {
    showIdeNotice(context, 'File not found: ${link.target}');
    return;
  }
  await session.editors.openFile(
    path,
    line: link.line == null ? null : link.line! - 1,
    column: link.column == null ? 0 : link.column! - 1,
  );
}

/// The Run tool window (spec 044 §3.6, §3.8): one tab per command, xcross
/// jobs (builds, installs, device logs) and IDE tasks alike. File
/// references in the output are links.
class RunView extends StatefulWidget {
  const RunView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<RunView> createState() => _RunViewState();
}

class _RunViewState extends State<RunView> {
  final _scroll = ScrollController();
  bool _follow = true;

  ProjectSession get session => widget.session;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openLink(OutputLink link) =>
      openOutputLink(context, session, link);

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.jobs,
        services.ide.tasks,
        session.runSelection,
      ]),
      builder: (context, _) {
        final runs = <Object>[
          ...services.jobs.jobs.reversed.take(20),
          ...services.ide.tasks.runs.reversed,
        ]..sort((a, b) => _started(b).compareTo(_started(a)));
        var selected = session.runSelection.value;
        if (selected == null || !runs.contains(selected)) {
          selected = runs.firstOrNull;
        }
        return Row(
          children: [
            SizedBox(
              width: 220,
              child: Column(
                children: [
                  const PanelHeader(title: 'Run'),
                  Expanded(
                    child: runs.isEmpty
                        ? const PanelHint(
                            'Builds, tasks and tools you run appear here.',
                          )
                        : ListView(
                            children: [
                              for (final run in runs)
                                IdeRow(
                                  height: 28,
                                  selected: run == selected,
                                  onTap: () => session.runSelection.value = run,
                                  child: Row(
                                    children: [
                                      _statusIcon(c, run),
                                      const SizedBox(width: XSpace.s2),
                                      Expanded(
                                        child: Text(
                                          _title(run),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            Container(width: 1, color: c.border),
            Expanded(
              child: switch (selected) {
                null => const PanelHint('Nothing has run yet.'),
                final Job job => _JobPane(job: job),
                final TaskRun run => _taskPane(c, run),
                _ => const SizedBox.shrink(),
              },
            ),
          ],
        );
      },
    );
  }

  static DateTime _started(Object run) => switch (run) {
    final Job job => job.started,
    final TaskRun task => task.started,
    _ => DateTime(0),
  };

  static String _title(Object run) => switch (run) {
    final Job job => job.title,
    final TaskRun task => task.title,
    _ => '',
  };

  Widget _statusIcon(XColors c, Object run) {
    final (running, ok) = switch (run) {
      final Job job => (job.isRunning, job.status == JobStatus.succeeded),
      final TaskRun task => (
        task.isRunning,
        task.status == TaskStatus.succeeded,
      ),
      _ => (false, false),
    };
    if (running) {
      return SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(strokeWidth: 2, color: c.primary),
      );
    }
    return Icon(
      ok ? Icons.check_circle : Icons.cancel,
      size: 14,
      color: ok ? c.success : c.error,
    );
  }

  Widget _taskPane(XColors c, TaskRun run) {
    return ListenableBuilder(
      listenable: run,
      builder: (context, _) {
        if (_follow) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) {
              _scroll.jumpTo(_scroll.position.maxScrollExtent);
            }
          });
        }
        return Column(
          children: [
            Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${run.title} · ${run.isRunning ? 'running' : (run.status == TaskStatus.succeeded ? 'done' : run.status.name)} · ${run.elapsed.inSeconds} s',
                      overflow: TextOverflow.ellipsis,
                      style: XType.statusMeta.copyWith(color: c.textSecondary),
                    ),
                  ),
                  IdeIconButton(
                    icon: Icons.vertical_align_bottom,
                    tooltip: 'Follow output',
                    active: _follow,
                    onPressed: () => setState(() => _follow = !_follow),
                  ),
                  IdeIconButton(
                    icon: Icons.copy,
                    tooltip: 'Copy output',
                    onPressed: () => copyWithNotice(
                      context,
                      run.lines.map((l) => l.text).join('\n'),
                      'Output copied',
                    ),
                  ),
                  IdeIconButton(
                    icon: Icons.stop,
                    tooltip: 'Stop',
                    color: c.error,
                    onPressed: run.isRunning ? run.cancel : null,
                  ),
                  IdeIconButton(
                    icon: Icons.delete_outline,
                    tooltip: 'Remove from the list',
                    onPressed: run.isRunning
                        ? null
                        : () => Services.of(context).ide.tasks.remove(run),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                color: c.console,
                child: SelectionArea(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(XSpace.s2),
                    itemCount: run.lines.length,
                    itemBuilder: (context, i) => _line(c, run.lines[i]),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _line(XColors c, TaskLine line) {
    final style = XType.console.copyWith(
      color: line.error ? c.error : c.textPrimary,
      height: 1.35,
    );
    final links = findLinks(line.text);
    if (links.isEmpty) return Text(line.text, style: style);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final link in links) {
      if (link.start > at) {
        spans.add(TextSpan(text: line.text.substring(at, link.start)));
      }
      spans.add(
        TextSpan(
          text: line.text.substring(link.start, link.end),
          style: TextStyle(color: c.info, decoration: TextDecoration.underline),
          recognizer: TapGestureRecognizer()
            ..onTap = () => unawaited(_openLink(link)),
          mouseCursor: SystemMouseCursors.click,
        ),
      );
      at = link.end;
    }
    if (at < line.text.length) {
      spans.add(TextSpan(text: line.text.substring(at)));
    }
    return Text.rich(TextSpan(children: spans), style: style);
  }
}

class _JobPane extends StatelessWidget {
  const _JobPane({required this.job});

  final Job job;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(XSpace.s1),
    child: JobConsole(job: job, height: null, input: true, showTitle: true),
  );
}
