import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/lsp/dart_language_service.dart';
import '../../src/lsp/lsp_types.dart';
import '../editor/editor_model.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// The Problems tool window (spec 044 §3.2): every error, warning and hint
/// the analysis server reports, for the open file or the whole project.
class ProblemsView extends StatefulWidget {
  const ProblemsView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<ProblemsView> createState() => _ProblemsViewState();
}

class _ProblemsViewState extends State<ProblemsView> {
  bool _currentFile = false;
  final Set<DiagnosticSeverity> _hidden = {DiagnosticSeverity.hint};
  final Set<String> _collapsed = {};

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final session = widget.session;
    final language = session.language;
    return ListenableBuilder(
      listenable: Listenable.merge([language, session.editors]),
      builder: (context, _) {
        final active = session.editors.activeDocument?.path;
        final all = language.allDiagnostics;
        final files = <String, List<LspDiagnostic>>{};
        for (final entry in all.entries) {
          if (_currentFile &&
              (active == null ||
                  FileTab.keyOf(entry.key) != FileTab.keyOf(active))) {
            continue;
          }
          final shown = entry.value
              .where((d) => !_hidden.contains(d.severity))
              .toList();
          if (shown.isNotEmpty) files[entry.key] = shown;
        }
        final sorted = files.keys.toList()..sort();
        Widget toggle(
          DiagnosticSeverity s,
          IconData icon,
          Color color,
          int count,
        ) => Tooltip(
          message: '${_hidden.contains(s) ? 'Show' : 'Hide'} ${s.name}s',
          child: InkWell(
            onTap: () => setState(
              () => _hidden.contains(s) ? _hidden.remove(s) : _hidden.add(s),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: _hidden.contains(s) ? c.textMuted : color,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    '$count',
                    style: XType.statusMeta.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const [
                      ButtonSegment(value: false, label: Text('Project')),
                      ButtonSegment(value: true, label: Text('Current file')),
                    ],
                    selected: {_currentFile},
                    onSelectionChanged: (s) =>
                        setState(() => _currentFile = s.first),
                  ),
                  const SizedBox(width: XSpace.s3),
                  toggle(
                    DiagnosticSeverity.error,
                    Icons.error,
                    c.error,
                    language.count(DiagnosticSeverity.error),
                  ),
                  toggle(
                    DiagnosticSeverity.warning,
                    Icons.warning_amber_rounded,
                    c.warning,
                    language.count(DiagnosticSeverity.warning),
                  ),
                  toggle(
                    DiagnosticSeverity.information,
                    Icons.info_outline,
                    c.info,
                    language.count(DiagnosticSeverity.information),
                  ),
                  toggle(
                    DiagnosticSeverity.hint,
                    Icons.lightbulb_outline,
                    c.textSecondary,
                    language.count(DiagnosticSeverity.hint),
                  ),
                  const Spacer(),
                  if (language.analyzing)
                    Text(
                      'Analyzing…',
                      style: XType.statusMeta.copyWith(color: c.textMuted),
                    ),
                ],
              ),
            ),
            Expanded(
              child: switch (language.state) {
                _ when !session.trusted => const PanelHint(
                  ProjectSession.safeModeReason,
                  icon: Icons.shield_outlined,
                ),
                LanguageServerState.failed => PanelHint(
                  language.problem ?? 'The analysis server stopped.',
                  icon: Icons.error_outline,
                ),
                LanguageServerState.starting || LanguageServerState.stopped
                    when all.isEmpty =>
                  const PanelHint('The Dart analysis server is starting…'),
                _ when sorted.isEmpty => const PanelHint(
                  'No problems found.',
                  icon: Icons.check_circle_outline,
                ),
                _ => ListView(
                  children: [
                    for (final file in sorted) ...[
                      IdeRow(
                        onTap: () => setState(
                          () => _collapsed.contains(file)
                              ? _collapsed.remove(file)
                              : _collapsed.add(file),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _collapsed.contains(file)
                                  ? Icons.chevron_right
                                  : Icons.expand_more,
                              size: 16,
                              color: c.textMuted,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                session.files.contains(file)
                                    ? p.relative(file, from: session.root)
                                    : file,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: XSpace.s2),
                            Text(
                              '${files[file]!.length}',
                              style: XType.statusMeta.copyWith(
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!_collapsed.contains(file))
                        for (final d in files[file]!)
                          IdeRow(
                            indent: 22,
                            onTap: () => session.editors.openFile(
                              file,
                              line: d.range.start.line,
                              column: d.range.start.character,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  switch (d.severity) {
                                    DiagnosticSeverity.error => Icons.error,
                                    DiagnosticSeverity.warning =>
                                      Icons.warning_amber_rounded,
                                    DiagnosticSeverity.information =>
                                      Icons.info_outline,
                                    DiagnosticSeverity.hint =>
                                      Icons.lightbulb_outline,
                                  },
                                  size: 14,
                                  color: switch (d.severity) {
                                    DiagnosticSeverity.error => c.error,
                                    DiagnosticSeverity.warning => c.warning,
                                    DiagnosticSeverity.information => c.info,
                                    DiagnosticSeverity.hint => c.textSecondary,
                                  },
                                ),
                                const SizedBox(width: XSpace.s2),
                                Expanded(
                                  child: Text(
                                    d.message,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (d.code != null)
                                  Text(
                                    ' ${d.code}',
                                    style: XType.statusMeta.copyWith(
                                      color: c.textMuted,
                                    ),
                                  ),
                                const SizedBox(width: XSpace.s2),
                                Text(
                                  ':${d.range.start.line + 1}',
                                  style: XType.statusMeta.copyWith(
                                    color: c.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                    ],
                  ],
                ),
              },
            ),
          ],
        );
      },
    );
  }
}
