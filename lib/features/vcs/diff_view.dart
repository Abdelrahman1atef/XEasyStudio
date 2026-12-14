import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/vcs/line_diff.dart';
import '../../src/workspace/documents.dart';
import '../editor/editor_model.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Opens a diff as an editor tab (spec 044 §3.7). With [rightDocument], the
/// right side follows the live editor text and each change gets a revert
/// arrow, as in Android Studio's diff viewer.
void openDiffTab(
  ProjectSession session, {
  required String title,
  required String leftTitle,
  required String rightTitle,
  required String left,
  required String right,
  String? rightPath,
  Document? rightDocument,
  VoidCallback? onRestoreLeft,
}) {
  session.editors.openView(
    ViewTab(
      key: 'diff:$title',
      title: title,
      icon: Icons.difference_outlined,
      builder: (context) => DiffView(
        leftTitle: leftTitle,
        rightTitle: rightTitle,
        left: left,
        right: right,
        rightDocument: rightDocument,
        onOpenRight: rightPath == null
            ? null
            : () => session.editors.openFile(rightPath),
        onRestoreLeft: onRestoreLeft,
      ),
    ),
  );
}

/// One change block: rows [first, last] and the line ranges on each side.
class _Block {
  _Block(
    this.first,
    this.last,
    this.oldStart,
    this.oldCount,
    this.newStart,
    this.newCount,
  );
  final int first;
  final int last;
  final int oldStart;
  final int oldCount;
  final int newStart;
  final int newCount;

  LineChange get change => LineChange(
    oldCount == 0
        ? LineChangeKind.added
        : (newCount == 0 ? LineChangeKind.deleted : LineChangeKind.modified),
    newStart,
    newCount,
    oldStart,
    oldCount,
  );
}

class DiffView extends StatefulWidget {
  const DiffView({
    super.key,
    required this.leftTitle,
    required this.rightTitle,
    required this.left,
    required this.right,
    this.rightDocument,
    this.onOpenRight,
    this.onRestoreLeft,
  });

  final String leftTitle;
  final String rightTitle;
  final String left;
  final String right;
  final Document? rightDocument;
  final VoidCallback? onOpenRight;
  final VoidCallback? onRestoreLeft;

  @override
  State<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends State<DiffView> {
  late List<DiffRow> _rows;
  late List<String> _leftLines;
  late List<String> _rightLines;
  late List<_Block> _blocks;
  final _scroll = ScrollController();
  static const _rowHeight = 20.0;
  bool _onlyChanges = false;
  bool _unified = false;
  bool _ignoreWhitespace = false;

  String get _right => widget.rightDocument?.text ?? widget.right;

  @override
  void initState() {
    super.initState();
    widget.rightDocument?.addListener(_documentChanged);
    _compute();
  }

  @override
  void didUpdateWidget(DiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rightDocument != widget.rightDocument) {
      oldWidget.rightDocument?.removeListener(_documentChanged);
      widget.rightDocument?.addListener(_documentChanged);
    }
    if (oldWidget.left != widget.left || oldWidget.right != widget.right) {
      _compute();
    }
  }

  void _documentChanged() {
    if (mounted) setState(_compute);
  }

  static String _normalize(String line) =>
      line.trim().replaceAll(RegExp(r'\s+'), ' ');

  void _compute() {
    final right = _right;
    _leftLines = widget.left.split('\n');
    _rightLines = right.split('\n');
    _rows = _ignoreWhitespace
        ? sideBySideRows(
            _leftLines.map(_normalize).join('\n'),
            _rightLines.map(_normalize).join('\n'),
          )
        : sideBySideRows(widget.left, right);
    _blocks = [];
    var nextOld = 0, nextNew = 0;
    int? first;
    var oldStart = 0, newStart = 0, oldCount = 0, newCount = 0;
    for (var i = 0; i <= _rows.length; i++) {
      final row = i < _rows.length ? _rows[i] : null;
      final changed = row != null && row.kind != RowKind.equal;
      if (changed && first == null) {
        first = i;
        oldStart = row.oldLine ?? nextOld;
        newStart = row.newLine ?? nextNew;
        oldCount = 0;
        newCount = 0;
      }
      if (!changed && first != null) {
        _blocks.add(
          _Block(first, i - 1, oldStart, oldCount, newStart, newCount),
        );
        first = null;
      }
      if (row == null) break;
      if (changed) {
        if (row.oldLine != null) oldCount++;
        if (row.newLine != null) newCount++;
      }
      if (row.oldLine != null) nextOld = row.oldLine! + 1;
      if (row.newLine != null) nextNew = row.newLine! + 1;
    }
  }

  void _revert(_Block block) {
    final doc = widget.rightDocument;
    if (doc == null) return;
    doc.applyEdits([revertEdit(block.change, widget.left, doc.text)]);
  }

  List<int> get _visible {
    if (!_onlyChanges) return [for (var i = 0; i < _rows.length; i++) i];
    final keep = <int>{};
    for (final b in _blocks) {
      for (var k = b.first - 3; k <= b.last + 3; k++) {
        if (k >= 0 && k < _rows.length) keep.add(k);
      }
    }
    return keep.toList()..sort();
  }

  void _jump(bool next) {
    if (_blocks.isEmpty || _onlyChanges || _unified) return;
    final current = (_scroll.offset / _rowHeight).floor();
    final starts = [for (final b in _blocks) b.first];
    final target = next
        ? starts.firstWhere((s) => s > current + 3, orElse: () => starts.first)
        : starts.lastWhere(
            (s) => s < current + 3 - 1,
            orElse: () => starts.last,
          );
    _scroll.animateTo(
      ((target - 3) * _rowHeight).clamp(0, _scroll.position.maxScrollExtent),
      duration: XMotion.panel,
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    widget.rightDocument?.removeListener(_documentChanged);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final visible = _visible;
    final changes = _blocks.length;
    final blockAt = {for (final b in _blocks) b.first: b};
    // Whitespace is ignored line by line, so the blocks keep the real line
    // numbers and reverting stays exact.
    final canRevert =
        widget.rightDocument != null && !widget.rightDocument!.readOnly;
    return Container(
      color: c.editor,
      child: Column(
        children: [
          Container(
            height: 34,
            color: c.toolbar,
            padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
            child: Row(
              children: [
                IdeIconButton(
                  icon: Icons.arrow_upward,
                  tooltip: 'Previous Difference',
                  onPressed: changes == 0 ? null : () => _jump(false),
                ),
                IdeIconButton(
                  icon: Icons.arrow_downward,
                  tooltip: 'Next Difference',
                  onPressed: changes == 0 ? null : () => _jump(true),
                ),
                const SizedBox(width: XSpace.s2),
                Text(
                  changes == 0
                      ? 'No differences'
                      : '$changes difference${changes == 1 ? '' : 's'}',
                  style: XType.statusMeta.copyWith(color: c.textSecondary),
                ),
                const SizedBox(width: XSpace.s3),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: const [
                    ButtonSegment(value: false, label: Text('Side-by-side')),
                    ButtonSegment(value: true, label: Text('Unified')),
                  ],
                  selected: {_unified},
                  onSelectionChanged: (s) => setState(() => _unified = s.first),
                ),
                const SizedBox(width: XSpace.s2),
                FilterChip(
                  label: const Text('Ignore whitespace'),
                  selected: _ignoreWhitespace,
                  onSelected: (v) => setState(() {
                    _ignoreWhitespace = v;
                    _compute();
                  }),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: XSpace.s2),
                FilterChip(
                  label: const Text('Only changes'),
                  selected: _onlyChanges,
                  onSelected: (v) => setState(() => _onlyChanges = v),
                  visualDensity: VisualDensity.compact,
                ),
                const Spacer(),
                if (widget.onRestoreLeft != null)
                  TextButton.icon(
                    onPressed: widget.onRestoreLeft,
                    icon: const Icon(Icons.restore, size: 16),
                    label: Text('Restore "${widget.leftTitle}"'),
                  ),
                if (widget.onOpenRight != null)
                  TextButton.icon(
                    onPressed: widget.onOpenRight,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Edit file'),
                  ),
              ],
            ),
          ),
          Container(
            height: 26,
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            child: _unified
                ? _title(c, '${widget.leftTitle}  →  ${widget.rightTitle}')
                : Row(
                    children: [
                      Expanded(child: _title(c, widget.leftTitle)),
                      SizedBox(width: canRevert ? 28 : 1),
                      Expanded(child: _title(c, widget.rightTitle)),
                    ],
                  ),
          ),
          Expanded(
            child: SelectionArea(
              child: _unified
                  ? _unifiedList(c, visible)
                  : ListView.builder(
                      controller: _scroll,
                      itemExtent: _rowHeight,
                      itemCount: visible.length,
                      itemBuilder: (context, i) {
                        final index = visible[i];
                        return _row(
                          c,
                          _rows[index],
                          canRevert ? blockAt[index] : null,
                          canRevert,
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _title(XColors c, String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        overflow: TextOverflow.ellipsis,
        style: XType.panelHeading.copyWith(color: c.textSecondary),
      ),
    ),
  );

  /// Unified view: removed lines (−) then added lines (+), like `git diff`.
  Widget _unifiedList(XColors c, List<int> visible) {
    final lines = <(String, int?, int?, Color?)>[];
    for (final index in visible) {
      final row = _rows[index];
      final left = row.oldLine == null ? null : _leftLines[row.oldLine!];
      final right = row.newLine == null ? null : _rightLines[row.newLine!];
      switch (row.kind) {
        case RowKind.equal:
          lines.add(('  ${right ?? ''}', row.oldLine, row.newLine, null));
        case RowKind.delete:
          lines.add((
            '- ${left ?? ''}',
            row.oldLine,
            null,
            c.error.withValues(alpha: 0.16),
          ));
        case RowKind.insert:
          lines.add((
            '+ ${right ?? ''}',
            null,
            row.newLine,
            c.success.withValues(alpha: 0.16),
          ));
        case RowKind.change:
          lines.add((
            '- ${left ?? ''}',
            row.oldLine,
            null,
            c.error.withValues(alpha: 0.16),
          ));
          lines.add((
            '+ ${right ?? ''}',
            null,
            row.newLine,
            c.success.withValues(alpha: 0.16),
          ));
      }
    }
    final style = XType.mono.copyWith(color: c.textPrimary, height: 1.4);
    return ListView.builder(
      itemExtent: _rowHeight,
      itemCount: lines.length,
      itemBuilder: (context, i) {
        final (text, oldNo, newNo, bg) = lines[i];
        return Container(
          color: bg,
          child: Row(
            children: [
              SizedBox(
                width: 44,
                child: Text(
                  oldNo == null ? '' : '${oldNo + 1}',
                  textAlign: TextAlign.right,
                  style: style.copyWith(color: c.textMuted),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  newNo == null ? '' : '${newNo + 1}',
                  textAlign: TextAlign.right,
                  style: style.copyWith(color: c.textMuted),
                ),
              ),
              const SizedBox(width: XSpace.s2),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style: style,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _row(XColors c, DiffRow row, _Block? block, bool gutter) {
    final added = c.success.withValues(alpha: 0.14);
    final removed = c.error.withValues(alpha: 0.14);
    final changed = c.info.withValues(alpha: 0.14);
    final leftText = row.oldLine == null ? null : _leftLines[row.oldLine!];
    final rightText = row.newLine == null ? null : _rightLines[row.newLine!];
    List<InlineSpan>? leftSpans, rightSpans;
    if (row.kind == RowKind.change && leftText != null && rightText != null) {
      final (oldWords, newWords) = wordDiff(leftText, rightText);
      leftSpans = [
        for (final w in oldWords)
          TextSpan(
            text: w.text,
            style: w.changed
                ? TextStyle(backgroundColor: c.error.withValues(alpha: 0.35))
                : null,
          ),
      ];
      rightSpans = [
        for (final w in newWords)
          TextSpan(
            text: w.text,
            style: w.changed
                ? TextStyle(backgroundColor: c.success.withValues(alpha: 0.35))
                : null,
          ),
      ];
    }
    Color? leftBg, rightBg;
    switch (row.kind) {
      case RowKind.delete:
        leftBg = removed;
      case RowKind.insert:
        rightBg = added;
      case RowKind.change:
        leftBg = changed;
        rightBg = changed;
      case RowKind.equal:
        break;
    }
    return Row(
      children: [
        Expanded(child: _side(c, row.oldLine, leftText, leftSpans, leftBg)),
        if (gutter)
          Container(
            width: 28,
            color: c.toolbar,
            alignment: Alignment.center,
            child: block == null
                ? null
                : IdeIconButton(
                    icon: Icons.keyboard_double_arrow_right,
                    size: 20,
                    iconSize: 14,
                    color: c.info,
                    tooltip: 'Revert this change',
                    onPressed: () => _revert(block),
                  ),
          )
        else
          Container(width: 1, color: c.border),
        Expanded(child: _side(c, row.newLine, rightText, rightSpans, rightBg)),
      ],
    );
  }

  Widget _side(
    XColors c,
    int? number,
    String? text,
    List<InlineSpan>? spans,
    Color? background,
  ) {
    final style = XType.mono.copyWith(color: c.textPrimary, height: 1.4);
    return Container(
      color:
          background ??
          (text == null ? c.surfaceHover.withValues(alpha: 0.3) : null),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              number == null ? '' : '${number + 1}',
              textAlign: TextAlign.right,
              style: style.copyWith(color: c.textMuted),
            ),
          ),
          const SizedBox(width: XSpace.s2),
          Expanded(
            child: text == null
                ? const SizedBox.shrink()
                : Text.rich(
                    TextSpan(children: spans ?? [TextSpan(text: text)]),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: style,
                  ),
          ),
        ],
      ),
    );
  }
}
