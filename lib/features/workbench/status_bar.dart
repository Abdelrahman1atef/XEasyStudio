import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/lsp/dart_language_service.dart';
import '../../src/lsp/lsp_types.dart';
import '../../src/state/readiness.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/text_codec.dart';
import '../common/readiness_views.dart';
import '../licence/licence_views.dart';
import 'ide_widgets.dart';
import 'project_session.dart';
import 'workbench.dart';

/// The status bar (spec 044 §1): safe mode, background work, readiness,
/// licence, problems, caret, line endings, encoding and branch.
class IdeStatusBar extends StatelessWidget {
  const IdeStatusBar({super.key, required this.workbench});

  final Workbench workbench;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final session = workbench.session;
    final style = XType.statusMeta.copyWith(color: c.textSecondary);
    Widget item(Widget child, {VoidCallback? onTap, String? tooltip}) {
      final body = Padding(
        padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
        child: child,
      );
      final tappable = onTap == null
          ? body
          : InkWell(onTap: onTap, child: body);
      return tooltip == null
          ? tappable
          : Tooltip(message: tooltip, child: tappable);
    }

    XStatusBadge badge(String name, AreaHealth area) => XStatusBadge(
      compact: true,
      status: statusOfHealth(area.health),
      label: name,
    );

    return Container(
      height: 26,
      decoration: BoxDecoration(
        color: c.toolbar,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([
          services.readiness,
          services.licence,
          services.ide.tasks,
          services.jobs,
          if (session != null) ...[
            session.language,
            session.git,
            session.editors,
          ],
        ]),
        builder: (context, _) {
          final running =
              services.ide.tasks.runs.where((r) => r.isRunning).length +
              services.jobs.jobs.where((j) => j.isRunning).length;
          return Row(
            children: [
              if (session != null && !session.trusted)
                item(
                  Row(
                    children: [
                      Icon(Icons.shield_outlined, size: 14, color: c.warning),
                      const SizedBox(width: 4),
                      Text(
                        'Safe mode: trust project',
                        style: style.copyWith(color: c.warning),
                      ),
                    ],
                  ),
                  onTap: session.trust,
                  tooltip: ProjectSession.safeModeReason,
                ),
              if (session != null) _languageStatus(c, style, session),
              if (session?.git.busy case final busy?)
                item(
                  Row(
                    children: [
                      const SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      ),
                      const SizedBox(width: 6),
                      Text(busy, style: style),
                    ],
                  ),
                ),
              if (running > 0)
                item(
                  Text('$running running', style: style),
                  onTap: session == null
                      ? null
                      : () => session.layout.open('run', ToolWindowSide.bottom),
                ),
              const Spacer(),
              item(
                Row(
                  children: [
                    badge('Toolchain', services.readiness.toolchain),
                    const SizedBox(width: 6),
                    badge('Signing', services.readiness.signing),
                    const SizedBox(width: 6),
                    badge('iPhone', services.readiness.device),
                  ],
                ),
              ),
              item(
                XStatusBadge(
                  compact: true,
                  status: licenceBadgeStatus(services.licence.effective),
                  label: licenceBadgeLabel(
                    services.licence.effective,
                    DateTime.now().toUtc(),
                  ),
                ),
                tooltip: 'Licence (Settings → Studio)',
                onTap: () => services.ide.actions.perform('file.settings'),
              ),
              if (session != null) ...[
                item(
                  Row(
                    children: [
                      Icon(Icons.error, size: 12, color: c.error),
                      const SizedBox(width: 3),
                      Text(
                        '${session.language.count(DiagnosticSeverity.error)}',
                        style: style,
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 12,
                        color: c.warning,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${session.language.count(DiagnosticSeverity.warning)}',
                        style: style,
                      ),
                    ],
                  ),
                  tooltip: 'Problems',
                  onTap: () =>
                      session.layout.open('problems', ToolWindowSide.bottom),
                ),
                _DocumentStatus(session: session, style: style),
                if (session.git.status.branch case final branch?)
                  item(
                    Row(
                      children: [
                        Icon(Icons.call_split, size: 12, color: c.textMuted),
                        const SizedBox(width: 4),
                        Text(branch, style: style),
                      ],
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _languageStatus(XColors c, TextStyle style, ProjectSession session) {
    final language = session.language;
    final (text, color) = switch (language.state) {
      LanguageServerState.starting => ('Dart: starting…', c.textSecondary),
      LanguageServerState.failed => ('Dart analysis stopped', c.error),
      LanguageServerState.ready when language.analyzing => (
        'Analyzing…',
        c.textSecondary,
      ),
      LanguageServerState.ready => ('', c.textSecondary),
      LanguageServerState.stopped => ('', c.textSecondary),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Tooltip(
      message: language.problem ?? text,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
        child: Text(text, style: style.copyWith(color: color)),
      ),
    );
  }
}

class _DocumentStatus extends StatefulWidget {
  const _DocumentStatus({required this.session, required this.style});

  final ProjectSession session;
  final TextStyle style;

  @override
  State<_DocumentStatus> createState() => _DocumentStatusState();
}

class _DocumentStatusState extends State<_DocumentStatus> {
  Object? _for;
  DeferredListenable? _changes;

  ProjectSession get session => widget.session;
  TextStyle get style => widget.style;

  @override
  void dispose() {
    _changes?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = session.editors.activeDocument;
    if (doc == null) return const SizedBox.shrink();
    if (!identical(_for, doc)) {
      _changes?.dispose();
      _for = doc;
      // The caret changes during editor builds: update after the frame.
      _changes = DeferredListenable(Listenable.merge([doc, doc.controller]));
    }
    return ListenableBuilder(
      listenable: _changes!,
      builder: (context, _) {
        final caret = doc.caret;
        final here = session.language
            .diagnosticsOf(doc.path)
            .where((d) => d.range.containsLine(caret.line))
            .firstOrNull;
        return Row(
          children: [
            if (here != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
                  child: Text(
                    here.message,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
              child: Text(
                '${caret.line + 1}:${caret.column + 1}',
                style: style,
              ),
            ),
            PopupMenuButton<LineEnding>(
              tooltip: 'Line endings (saved as)',
              onSelected: (e) {
                doc.setLineEnding(e);
                showIdeNotice(context, 'Saves with ${e.label} line endings.');
              },
              itemBuilder: (context) => [
                for (final e in LineEnding.values)
                  PopupMenuItem(value: e, child: Text(e.label)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
                child: Text(doc.lineEnding.label, style: style),
              ),
            ),
            PopupMenuButton<TextEncodingKind>(
              tooltip: 'Encoding (saved as)',
              onSelected: (e) {
                doc.setEncoding(e);
                showIdeNotice(context, 'Saves as ${e.label}.');
              },
              itemBuilder: (context) => [
                for (final e in TextEncodingKind.values)
                  PopupMenuItem(value: e, child: Text(e.label)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
                child: Text(doc.encoding.label, style: style),
              ),
            ),
            if (doc.readOnly)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
                child: Text('Read-only', style: style),
              ),
          ],
        );
      },
    );
  }
}
