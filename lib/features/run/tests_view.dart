import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/run/test_runner.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'run_actions.dart';

/// The Tests tool window (spec 044 §3.6): the tree of the last test run,
/// with pass/fail, times and output; rerun failed or everything.
class TestsView extends StatefulWidget {
  const TestsView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<TestsView> createState() => _TestsViewState();
}

class _TestsViewState extends State<TestsView> {
  TestNode? _selected;
  bool _onlyFailed = false;
  final Set<TestNode> _collapsed = {};

  ProjectSession get session => widget.session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return ValueListenableBuilder<TestSession?>(
      valueListenable: session.tests,
      builder: (context, tests, _) {
        if (tests == null) {
          return PanelHint(
            'Run tests from the gutter arrows in a test file, or run them all.',
            icon: Icons.science_outlined,
            action: FilledButton(
              onPressed: () => runTests(context, session),
              child: const Text('Run all tests'),
            ),
          );
        }
        return ListenableBuilder(
          listenable: tests,
          builder: (context, _) => Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(
                        horizontal: XSpace.s2,
                      ),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.border)),
                      ),
                      child: Row(
                        children: [
                          if (!tests.finished)
                            SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.primary,
                              ),
                            )
                          else
                            Icon(
                              tests.success ?? false
                                  ? Icons.check_circle
                                  : Icons.cancel,
                              size: 16,
                              color: tests.success ?? false
                                  ? c.success
                                  : c.error,
                            ),
                          const SizedBox(width: XSpace.s2),
                          Text(
                            '${tests.passed} passed · ${tests.failed} failed · ${tests.skipped} skipped',
                            style: XType.statusMeta.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                          const Spacer(),
                          IdeIconButton(
                            icon: Icons.filter_alt_outlined,
                            tooltip: 'Show only failed',
                            active: _onlyFailed,
                            onPressed: () =>
                                setState(() => _onlyFailed = !_onlyFailed),
                          ),
                          IdeIconButton(
                            icon: Icons.replay,
                            tooltip: 'Rerun failed tests',
                            onPressed: tests.failedTests.isEmpty
                                ? null
                                : () => rerunFailedTests(context, session),
                          ),
                          IdeIconButton(
                            icon: Icons.play_arrow,
                            tooltip: 'Run all tests',
                            color: c.success,
                            onPressed: () => runTests(context, session),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final suite in tests.suites)
                            ..._rows(c, suite, 0),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Container(width: 1, color: c.border),
              SizedBox(
                width: 380,
                child: _selected == null
                    ? const PanelHint('Select a test to see its output.')
                    : Container(
                        color: c.console,
                        padding: const EdgeInsets.all(XSpace.s2),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            _selected!.output.isEmpty
                                ? '(no output)'
                                : _selected!.output.toString(),
                            style: XType.console.copyWith(color: c.textPrimary),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Iterable<Widget> _rows(XColors c, TestNode node, int depth) sync* {
    final state = node.effectiveState;
    if (_onlyFailed && state != TestState.failed && state != TestState.error) {
      return;
    }
    final collapsed = _collapsed.contains(node);
    yield IdeRow(
      indent: depth * 14.0,
      selected: _selected == node,
      onTap: () => setState(() {
        _selected = node;
        if (node.isGroup) {
          collapsed ? _collapsed.remove(node) : _collapsed.add(node);
        }
      }),
      onDoubleTap: node.suitePath == null
          ? null
          : () => unawaited(
              session.editors.openFile(
                p.join(session.root, node.suitePath!),
                line: node.line == null ? null : node.line! - 1,
              ),
            ),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            child: node.isGroup
                ? Icon(
                    collapsed ? Icons.chevron_right : Icons.expand_more,
                    size: 15,
                    color: c.textMuted,
                  )
                : null,
          ),
          Icon(
            switch (state) {
              TestState.passed => Icons.check_circle,
              TestState.failed || TestState.error => Icons.cancel,
              TestState.skipped => Icons.remove_circle_outline,
              TestState.running => Icons.timelapse,
            },
            size: 14,
            color: switch (state) {
              TestState.passed => c.success,
              TestState.failed || TestState.error => c.error,
              TestState.skipped => c.textMuted,
              TestState.running => c.primary,
            },
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              node.isGroup && depth == 0 ? node.name : node.shortName,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    if (node.isGroup && !collapsed) {
      for (final child in node.children) {
        yield* _rows(c, child, depth + 1);
      }
    }
  }
}
