import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/vcs/merge_conflicts.dart';
import '../../src/workspace/documents.dart';
import '../editor/editor_model.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Opens the merge tool for a conflicted file (spec 044 §3.7, Phase 5b).
void openMergeTab(ProjectSession session, String path) {
  session.editors.openView(
    ViewTab(
      key: 'merge:${FileTab.keyOf(path)}',
      title: 'Merge ${p.basename(path)}',
      icon: Icons.call_merge,
      builder: (context) => MergeView(session: session, path: path),
    ),
  );
}

/// Each conflict as "Yours | Theirs" with accept buttons; when none are
/// left, the file is saved and marked resolved.
class MergeView extends StatefulWidget {
  const MergeView({super.key, required this.session, required this.path});

  final ProjectSession session;
  final String path;

  @override
  State<MergeView> createState() => _MergeViewState();
}

class _MergeViewState extends State<MergeView> {
  Document? _doc;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final doc = await widget.session.documents.open(widget.path);
      doc.addListener(_changed);
      if (mounted) setState(() => _doc = doc);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _doc?.removeListener(_changed);
    super.dispose();
  }

  void _resolve(int index, ConflictChoice choice) {
    final doc = _doc!;
    _replaceAll(doc, resolveConflict(doc.text, index, choice));
  }

  void _resolveAll(ConflictChoice choice) {
    final doc = _doc!;
    _replaceAll(doc, resolveAll(doc.text, choice));
  }

  static void _replaceAll(Document doc, String text) {
    final last = doc.controller.lineCount - 1;
    doc.applyEdits([
      TextRangeEdit(
        startLine: 0,
        startColumn: 0,
        endLine: last,
        endColumn: doc.controller.codeLines[last].length,
        newText: text,
      ),
    ]);
  }

  Future<void> _markResolved() async {
    final doc = _doc!;
    await widget.session.documents.save(doc);
    final outcome = await widget.session.git.markResolved([doc.path]);
    if (!mounted) return;
    showIdeNotice(
      context,
      outcome.ok
          ? '${doc.name} is marked resolved.'
          : 'git could not mark it: ${outcome.message}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final doc = _doc;
    if (_error != null) return PanelHint('$_error');
    if (doc == null) return const Center(child: CircularProgressIndicator());
    final regions = parseConflicts(doc.text);
    return Container(
      color: c.editor,
      child: Column(
        children: [
          // The buttons move to a second line when the tab is narrow.
          Container(
            constraints: const BoxConstraints(minHeight: 40),
            width: double.infinity,
            color: c.toolbar,
            padding: const EdgeInsets.symmetric(
              horizontal: XSpace.s3,
              vertical: 2,
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 2,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.call_merge,
                        size: 18,
                        color: regions.isEmpty ? c.success : c.error,
                      ),
                      const SizedBox(width: XSpace.s2),
                      Flexible(
                        child: Text(
                          regions.isEmpty
                              ? 'No conflicts left in ${doc.name}.'
                              : '${regions.length} conflict${regions.length == 1 ? '' : 's'} in ${doc.name}',
                          overflow: TextOverflow.ellipsis,
                          style: XType.body.copyWith(color: c.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (regions.isNotEmpty) ...[
                      TextButton(
                        onPressed: () => _resolveAll(ConflictChoice.ours),
                        child: const Text('Accept all yours'),
                      ),
                      TextButton(
                        onPressed: () => _resolveAll(ConflictChoice.theirs),
                        child: const Text('Accept all theirs'),
                      ),
                    ],
                    TextButton(
                      onPressed: () =>
                          widget.session.editors.openFile(doc.path),
                      child: const Text('Edit file'),
                    ),
                    const SizedBox(width: XSpace.s2),
                    FilledButton(
                      onPressed: regions.isEmpty ? _markResolved : null,
                      child: const Text('Save and mark resolved'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: regions.isEmpty
                ? const PanelHint(
                    'Every conflict is resolved. Save and mark the file resolved to continue the merge.',
                    icon: Icons.check_circle_outline,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(XSpace.s3),
                    itemCount: regions.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: XSpace.s3),
                    itemBuilder: (context, i) => _region(c, regions[i], i),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _region(XColors c, ConflictRegion region, int index) {
    Widget side(
      String title,
      List<String> lines,
      Color color,
      ConflictChoice choice,
    ) => Expanded(
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: color.withValues(alpha: 0.6)),
          borderRadius: BorderRadius.circular(XRadius.sm),
          color: color.withValues(alpha: 0.08),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: XSpace.s2,
                vertical: 4,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: XType.panelHeading.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _resolve(index, choice),
                    child: const Text('Accept'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(XSpace.s2),
              child: SelectableText(
                lines.isEmpty ? '(nothing)' : lines.join('\n'),
                style: XType.mono.copyWith(color: c.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'Conflict ${index + 1}, line ${region.startLine + 1}',
              style: XType.card.copyWith(color: c.textPrimary),
            ),
            const Spacer(),
            TextButton(
              onPressed: () => _resolve(index, ConflictChoice.both),
              child: const Text('Accept both'),
            ),
          ],
        ),
        const SizedBox(height: XSpace.s2),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              side(
                'Yours (${region.oursLabel.isEmpty ? 'HEAD' : region.oursLabel})',
                region.ours,
                c.info,
                ConflictChoice.ours,
              ),
              const SizedBox(width: XSpace.s3),
              // The common ancestor, when git wrote it (diff3 style).
              if (region.base != null) ...[
                side(
                  'Base (before both)',
                  region.base!,
                  c.textMuted,
                  ConflictChoice.base,
                ),
                const SizedBox(width: XSpace.s3),
              ],
              side(
                'Theirs (${region.theirsLabel})',
                region.theirs,
                c.warning,
                ConflictChoice.theirs,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
