import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/lsp/lsp_types.dart';
import '../../src/run/test_runner.dart';
import '../../src/vcs/git_models.dart';
import '../../src/vcs/line_diff.dart';
import '../../src/vcs/merge_conflicts.dart';
import '../../src/workbench/ide_settings.dart';
import '../../src/workspace/documents.dart';
import '../lsp/code_navigation.dart';
import '../run/run_actions.dart';
import '../vcs/diff_view.dart';
import '../vcs/merge_view.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'editor_model.dart';
import 'editor_ops.dart';
import 'find_panel.dart';
import 'span_decorator.dart';
import 'syntax.dart';
import 'view_controller.dart';

/// The code editor for one file tab (spec 044 §3.1–3.2): highlighting, a
/// gutter with git marks, problems, test arrows and blame, error underlines,
/// completion, quick fixes and quick documentation.
class CodeEditorView extends StatefulWidget {
  const CodeEditorView({
    super.key,
    required this.session,
    required this.tab,
    required this.document,
    required this.active,
  });

  final ProjectSession session;
  final FileTab tab;
  final Document document;

  /// This editor is the focused group's visible tab.
  final bool active;

  @override
  State<CodeEditorView> createState() => _CodeEditorViewState();
}

class _CodeEditorViewState extends State<CodeEditorView>
    implements EditorHandle {
  late CodeFindController _find;

  /// This view's own handle on the document's controller (split views of
  /// one file each get one).
  late EditorViewController _view;
  final _scroll = CodeScrollController();
  final _focus = FocusNode(debugLabel: 'code editor');
  final _editorKey = GlobalKey();
  CodeIndicatorValueNotifier? _indicator;
  double _gutterWidth = 60;

  String? _gitBase;
  List<LineChange> _gitChanges = const [];
  Timer? _gitTimer;
  String? _gitOid;

  List<BlameLine>? _blame;
  bool _annotate = false;

  List<(int, String?)> _tests = const [];
  bool _hasConflicts = false;
  Timer? _scanTimer;

  StreamSubscription<String>? _diagnosticsSub;
  List<LspDiagnostic> _diagnostics = const [];

  // Completion.
  OverlayEntry? _completionEntry;
  _CompletionModel? _completion;
  Timer? _completionTimer;
  int _completionSeq = 0;
  int _lastLineLength = -1;
  int _lastLine = -1;

  // Quick doc / parameter info.
  OverlayEntry? _infoEntry;

  Document get doc => widget.document;
  ProjectSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    _wire();
    _focus.addListener(_onFocusChange);
    session.editors.focusRequest.addListener(_onFocusRequest);
    session.git.addListener(_onGitChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _afterFrame());
  }

  void _wire() {
    _view = EditorViewController(doc.controller);
    _find = CodeFindController(_view);
    doc.decorator = _decorate;
    doc.addListener(_onDocChanged);
    doc.controller.addListener(_onSelection);
    session.editorHandles[widget.tab.key] = this;
    _diagnostics = session.language.diagnosticsOf(doc.path);
    final key = FileTab.keyOf(doc.path);
    _diagnosticsSub = session.language.diagnosticsChanged.listen((changed) {
      if (changed != key || !mounted) return;
      setState(() => _diagnostics = session.language.diagnosticsOf(doc.path));
      doc.controller.forceRepaint();
    });
    _scan();
    unawaited(_loadGitBase());
  }

  void _unwire(Document old) {
    if (old.decorator == _decorate) old.decorator = null;
    old.removeListener(_onDocChanged);
    old.controller.removeListener(_onSelection);
    _diagnosticsSub?.cancel();
    _find.dispose();
    _view.dispose();
    if (session.editorHandles[widget.tab.key] == this) {
      session.editorHandles.remove(widget.tab.key);
    }
  }

  @override
  void didUpdateWidget(CodeEditorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document != widget.document) {
      _unwire(oldWidget.document);
      _wire();
    }
    if (widget.active && !oldWidget.active) {
      session.editorHandles[widget.tab.key] = this;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _afterFrame());
  }

  @override
  void dispose() {
    _unwire(doc);
    session.editors.focusRequest.removeListener(_onFocusRequest);
    session.git.removeListener(_onGitChanged);
    _gitTimer?.cancel();
    _scanTimer?.cancel();
    _completionTimer?.cancel();
    _closeCompletion();
    _closeInfo();
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    super.dispose();
  }

  void _afterFrame() {
    if (!mounted) return;
    final editors = session.editors;
    if (editors.focusKey == widget.tab.key &&
        widget.active &&
        editors.activeTab == widget.tab) {
      editors.focusKey = null;
      _focus.requestFocus();
    }
    final reveal = widget.tab.pendingReveal;
    if (reveal != null) {
      widget.tab.pendingReveal = null;
      doc.select(reveal.line, reveal.column, reveal.length);
    }
    if (widget.active &&
        session.editors.activeTab == widget.tab &&
        reveal != null) {
      _focus.requestFocus();
    }
  }

  /// The editor the user types in measures the cursor moves.
  void _onFocusChange() {
    if (_focus.hasFocus) _view.takeOver();
  }

  void _onFocusRequest() {
    if (!widget.active || session.editors.activeTab != widget.tab) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        session.editors.focusKey = null;
        _focus.requestFocus();
        _afterFrame();
      }
    });
  }

  // ---------------------------------------------------------------- git

  void _onGitChanged() {
    final oid = session.git.status.oid;
    if (oid != _gitOid) unawaited(_loadGitBase());
  }

  Future<void> _loadGitBase() async {
    final git = session.git;
    _gitOid = git.status.oid;
    if (!git.isRepo || git.status.initial) {
      if (mounted) setState(() => _gitChanges = const []);
      return;
    }
    final status = git.statusOf(doc.path);
    if (status != null && status.untracked) {
      _gitBase = null;
      if (mounted) setState(() => _gitChanges = const []);
      return;
    }
    _gitBase = await git.fileAt('HEAD', doc.path);
    _recomputeGit();
  }

  void _recomputeGit() {
    final base = _gitBase;
    if (!mounted) return;
    setState(
      () => _gitChanges = base == null ? const [] : lineChanges(base, doc.text),
    );
  }

  // ------------------------------------------------------------ changes

  void _onDocChanged() {
    _gitTimer?.cancel();
    _gitTimer = Timer(const Duration(milliseconds: 250), _recomputeGit);
    _scanTimer?.cancel();
    _scanTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(_scan);
    });
    if (_blame != null && _annotate) _blame = null;
    _maybeComplete();
  }

  void _scan() {
    _tests = doc.path.endsWith('_test.dart')
        ? findTestDeclarations(doc.text)
        : const [];
    _hasConflicts =
        doc.text.contains('\n<<<<<<< ') || doc.text.startsWith('<<<<<<< ');
  }

  void _onSelection() {
    final completion = _completion;
    if (completion != null) {
      final caret = doc.caret;
      if (caret.line != completion.line ||
          caret.column < completion.wordStart) {
        _closeCompletion();
      }
    }
    if (_infoEntry != null) _closeInfo();
  }

  // ---------------------------------------------------- decorations

  TextSpan _decorate({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
  }) {
    if (_diagnostics.isEmpty) return textSpan;
    final s = XTheme.of(context);
    final decorations = <SpanDecoration>[];
    for (final d in _diagnostics) {
      if (!d.range.containsLine(index)) continue;
      final color = switch (d.severity) {
        DiagnosticSeverity.error => s.colors.error,
        DiagnosticSeverity.warning => s.colors.warning,
        _ => s.colors.info,
      };
      var start = d.range.start.line == index ? d.range.start.character : 0;
      var end = d.range.end.line == index
          ? d.range.end.character
          : codeLine.length;
      start = start.clamp(0, codeLine.length);
      end = end.clamp(0, codeLine.length);
      if (end <= start) {
        // An empty range (a missing token): mark the next character.
        end = math.min(start + 1, codeLine.length);
        if (end <= start) continue;
      }
      decorations.add(
        SpanDecoration(
          start,
          end,
          TextStyle(
            decoration: d.severity == DiagnosticSeverity.hint
                ? TextDecoration.underline
                : TextDecoration.underline,
            decorationStyle: d.severity == DiagnosticSeverity.hint
                ? TextDecorationStyle.dotted
                : TextDecorationStyle.wavy,
            decorationColor: color,
            decorationThickness: 1.4,
          ),
        ),
      );
    }
    return decorateSpan(textSpan, decorations);
  }

  // -------------------------------------------------------- handle API

  @override
  void focus() => _focus.requestFocus();

  @override
  bool get annotating => _annotate;

  @override
  void find({bool replace = false}) {
    if (replace && !doc.readOnly) {
      _find.replaceMode();
    } else {
      _find.findMode();
    }
    final selected = doc.controller.selectedText;
    if (selected.isNotEmpty && !selected.contains('\n')) {
      _find.findInputController.text = selected;
    }
    _find.focusOnFindInput();
  }

  @override
  Future<void> toggleAnnotate() async {
    if (_annotate) {
      setState(() {
        _annotate = false;
        _blame = null;
      });
      return;
    }
    if (!session.git.isRepo) {
      showIdeNotice(context, 'This project is not in a git repository.');
      return;
    }
    final blame = await session.git.blame(
      doc.path,
      contents: doc.dirty ? doc.text : null,
    );
    if (!mounted) return;
    if (blame.isEmpty) {
      showIdeNotice(context, 'git has no history for this file yet.');
      return;
    }
    setState(() {
      _annotate = true;
      _blame = blame;
    });
  }

  // -------------------------------------------------------- completion

  bool _isWordChar(int c) =>
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c == 36;

  void _maybeComplete() {
    if (!_focus.hasFocus || doc.language != 'dart' || !session.language.ready) {
      return;
    }
    final caret = doc.caret;
    final line = doc.controller.codeLines[caret.line].text;
    final typed = caret.line == _lastLine && line.length == _lastLineLength + 1;
    _lastLine = caret.line;
    _lastLineLength = line.length;
    final completion = _completion;
    if (completion != null) {
      final prefix = prefixAtCaret(doc);
      if (prefix.start != completion.wordStart ||
          caret.line != completion.line) {
        _closeCompletion();
      } else {
        completion.filter(prefix.prefix);
        if (completion.shown.isEmpty && !completion.incomplete) {
          _closeCompletion();
        } else {
          _completionEntry?.markNeedsBuild();
          if (completion.incomplete) _scheduleCompletion();
        }
        return;
      }
    }
    if (!typed || caret.column == 0) return;
    final last = line.codeUnitAt(caret.column - 1);
    if (_isWordChar(last) || last == 46 /* . */ ) _scheduleCompletion();
  }

  void _scheduleCompletion() {
    _completionTimer?.cancel();
    _completionTimer = Timer(
      const Duration(milliseconds: 140),
      _requestCompletion,
    );
  }

  @override
  void triggerCompletion() {
    _completionTimer?.cancel();
    unawaited(_requestCompletion(explicit: true));
  }

  Future<void> _requestCompletion({bool explicit = false}) async {
    if (!mounted || !session.language.ready) {
      if (explicit && mounted) {
        showIdeNotice(
          context,
          session.language.problem ?? 'The Dart analysis server is not ready.',
        );
      }
      return;
    }
    final seq = ++_completionSeq;
    final caret = doc.caret;
    final version = doc.version;
    try {
      final result = await session.language.completion(
        doc.path,
        caret.line,
        caret.column,
      );
      if (!mounted || seq != _completionSeq) return;
      final now = doc.caret;
      if (now.line != caret.line) return;
      if (doc.version != version && !explicit) {
        // The user kept typing: filter what we have.
      }
      final prefix = prefixAtCaret(doc);
      final model = _CompletionModel(
        all: result.items,
        line: now.line,
        wordStart: prefix.start,
        incomplete: result.incomplete,
      )..filter(prefix.prefix);
      if (model.shown.isEmpty) {
        _closeCompletion();
        return;
      }
      _completion = model;
      _showCompletion();
    } on Object {
      // A cancelled or failed request shows nothing.
    }
  }

  Offset? _caretGlobal() {
    final value = _indicator?.value;
    final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
    if (value == null || box == null || !box.attached) return null;
    final caret = doc.caret;
    final paragraph = value.paragraphs
        .where((x) => x.index == caret.line)
        .firstOrNull;
    if (paragraph == null) return null;
    final local =
        paragraph.getOffset(TextPosition(offset: caret.column)) ?? Offset.zero;
    return box.localToGlobal(
      Offset(
        _gutterWidth + 1 + paragraph.offset.dx + local.dx,
        paragraph.offset.dy + local.dy + paragraph.preferredLineHeight,
      ),
    );
  }

  void _showCompletion() {
    final at = _caretGlobal();
    if (at == null) return;
    if (_completionEntry != null) {
      _completionEntry!.markNeedsBuild();
      return;
    }
    _completionEntry = OverlayEntry(
      builder: (context) {
        final model = _completion;
        if (model == null) return const SizedBox.shrink();
        final position = _caretGlobal() ?? at;
        final size = MediaQuery.sizeOf(context);
        const width = 460.0, height = 260.0;
        final left = math.min(position.dx, size.width - width - 8);
        final below = position.dy + height < size.height - 8;
        return Positioned(
          left: math.max(8, left),
          top: below ? position.dy + 2 : position.dy - height - 24,
          width: width,
          height: height,
          child: TapRegion(
            onTapOutside: (_) => _closeCompletion(),
            child: _CompletionPopup(
              model: model,
              onAccept: (item) => unawaited(_accept(item)),
            ),
          ),
        );
      },
    );
    Overlay.of(context, rootOverlay: true).insert(_completionEntry!);
  }

  void _closeCompletion() {
    _completionEntry?.remove();
    _completionEntry = null;
    _completion = null;
  }

  Future<void> _accept(LspCompletionItem item) async {
    final model = _completion;
    _closeCompletion();
    if (model == null) return;
    var chosen = item;
    if (chosen.additionalTextEdits.isEmpty && chosen.raw.containsKey('data')) {
      chosen = await session.language.resolveCompletion(chosen);
    }
    final caret = doc.caret;
    final edit = chosen.textEdit;
    final newText = edit == null ? chosen.text : _stripSnippet(edit.newText);
    final start = edit != null && edit.range.start.line == caret.line
        ? edit.range.start.character
        : model.wordStart;
    final extra = [
      for (final e in chosen.additionalTextEdits) ProjectSession.toRangeEdit(e),
    ];
    var lineShift = 0;
    for (final e in extra) {
      if (e.startLine < caret.line) {
        lineShift +=
            '\n'.allMatches(e.newText).length - (e.endLine - e.startLine);
      }
    }
    final inserted = newText.split('\n');
    final caretAfter = (
      line: caret.line + lineShift + inserted.length - 1,
      column: inserted.length == 1
          ? start + newText.length
          : inserted.last.length,
    );
    doc.applyEdits([
      TextRangeEdit(
        startLine: caret.line,
        startColumn: start,
        endLine: caret.line,
        endColumn: caret.column,
        newText: newText,
      ),
      ...extra,
    ], caretAfter: caretAfter);
    _lastLineLength = doc.controller.codeLines[doc.caret.line].length;
    // Typing "(" after a method name shows its parameters.
    if (newText.endsWith('(')) unawaited(parameterInfo());
  }

  static String _stripSnippet(String text) => text
      .replaceAllMapped(RegExp(r'\$\{\d+:([^}]*)\}'), (m) => m[1]!)
      .replaceAll(RegExp(r'\$\{\d+\}|\$\d+'), '');

  bool _moveCompletion(int delta) {
    final model = _completion;
    if (model == null) return false;
    model.move(delta);
    _completionEntry?.markNeedsBuild();
    return true;
  }

  // ------------------------------------------------- quick fix and docs

  @override
  Future<void> quickFix() async {
    if (!session.language.ready) {
      showIdeNotice(
        context,
        session.language.problem ?? 'The Dart analysis server is not ready.',
      );
      return;
    }
    final s = doc.controller.selection;
    final range = LspRange(
      LspPosition(s.startIndex, s.startOffset),
      LspPosition(s.endIndex, s.endOffset),
    );
    final here = [
      for (final d in _diagnostics)
        if (d.range.containsLine(s.extentIndex)) d,
    ];
    List<LspCodeAction> actions;
    try {
      actions = await session.language.codeActions(
        doc.path,
        range,
        diagnostics: here,
      );
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, '$e');
      return;
    }
    if (!mounted) return;
    if (actions.isEmpty) {
      showIdeNotice(context, 'No fixes or actions here.');
      return;
    }
    actions.sort((a, b) {
      int rank(LspCodeAction x) => x.preferred ? 0 : (x.isQuickFix ? 1 : 2);
      return rank(a).compareTo(rank(b));
    });
    final at = _caretGlobal() ?? Offset.zero;
    final chosen = await showIdeMenu<LspCodeAction>(context, at, [
      for (final a in actions.take(40))
        ideMenuItem(
          a,
          a.title,
          icon: a.isQuickFix
              ? Icons.lightbulb_outline
              : Icons.auto_fix_high_outlined,
        ),
    ]);
    if (chosen == null) return;
    try {
      await runCodeAction(session, chosen);
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, '$e');
    }
  }

  @override
  Future<void> quickDoc() async {
    if (!session.language.ready) return;
    final caret = doc.caret;
    try {
      final hover = await session.language.hover(
        doc.path,
        caret.line,
        caret.column,
      );
      if (!mounted) return;
      if (hover == null) {
        showIdeNotice(context, 'No documentation here.');
        return;
      }
      _showInfo(_plainMarkdown(hover.text));
    } on Object {
      // Nothing to show.
    }
  }

  @override
  Future<void> parameterInfo() async {
    if (!session.language.ready) return;
    final caret = doc.caret;
    try {
      final help = await session.language.signatureHelp(
        doc.path,
        caret.line,
        caret.column,
      );
      if (!mounted || help == null) return;
      final params = [
        for (var i = 0; i < help.parameters.length; i++)
          i == help.active ? '▶ ${help.parameters[i]}' : help.parameters[i],
      ];
      _showInfo(
        [help.label, if (params.isNotEmpty) params.join('\n')].join('\n\n'),
      );
    } on Object {
      // Nothing to show.
    }
  }

  static String _plainMarkdown(String text) => text
      .replaceAll(RegExp(r'```\w*\n?'), '')
      .replaceAll(RegExp(r'\*\*([^*]+)\*\*'), r'$1')
      .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m[1]!)
      .trim();

  void _showInfo(String text) {
    _closeInfo();
    final at = _caretGlobal();
    if (at == null) return;
    _infoEntry = OverlayEntry(
      builder: (context) {
        final c = XTheme.of(context).colors;
        final size = MediaQuery.sizeOf(context);
        return Positioned(
          left: math.max(8, math.min(at.dx, size.width - 520)),
          top: at.dy + 4,
          child: TapRegion(
            onTapOutside: (_) => _closeInfo(),
            child: Material(
              elevation: 8,
              color: c.surfaceElevated,
              borderRadius: BorderRadius.circular(XRadius.sm),
              child: Container(
                constraints: const BoxConstraints(
                  maxWidth: 500,
                  maxHeight: 320,
                ),
                padding: const EdgeInsets.all(XSpace.s3),
                decoration: BoxDecoration(
                  border: Border.all(color: c.border),
                  borderRadius: BorderRadius.circular(XRadius.sm),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: XType.mono.copyWith(color: c.textPrimary),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    Overlay.of(context, rootOverlay: true).insert(_infoEntry!);
  }

  void _closeInfo() {
    _infoEntry?.remove();
    _infoEntry = null;
  }

  // -------------------------------------------------------- shortcuts

  Map<Type, Action<Intent>> _overrides() => {
    CodeShortcutCursorMoveIntent: CallbackAction<CodeShortcutCursorMoveIntent>(
      onInvoke: (intent) {
        if (intent.direction == AxisDirection.up && _moveCompletion(-1)) {
          return null;
        }
        if (intent.direction == AxisDirection.down && _moveCompletion(1)) {
          return null;
        }
        doc.controller.moveCursor(intent.direction);
        return null;
      },
    ),
    CodeShortcutNewLineIntent: CallbackAction<CodeShortcutNewLineIntent>(
      onInvoke: (_) {
        final model = _completion;
        if (model != null && model.selected != null) {
          unawaited(_accept(model.selected!));
        } else if (!doc.readOnly) {
          doc.controller.applyNewLine();
        }
        return null;
      },
    ),
    CodeShortcutIndentIntent: CallbackAction<CodeShortcutIndentIntent>(
      onInvoke: (_) {
        final model = _completion;
        if (model != null && model.selected != null) {
          unawaited(_accept(model.selected!));
        } else if (!doc.readOnly) {
          doc.controller.applyIndent();
        }
        return null;
      },
    ),
    CodeShortcutEscIntent: CallbackAction<CodeShortcutEscIntent>(
      onInvoke: (_) {
        if (_completion != null) {
          _closeCompletion();
        } else if (_infoEntry != null) {
          _closeInfo();
        } else if (_find.value != null) {
          _find.close();
        } else if (!doc.controller.selection.isCollapsed) {
          doc.controller.cancelSelection();
        }
        return null;
      },
    ),
  };

  // ------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.ide.settings;
    final theme = XTheme.of(context);
    final c = theme.colors;
    final fontSize = settings.editorFontSize;
    final lineCount = doc.controller.lineCount;
    final digits = math.max(3, '$lineCount'.length);
    final numberWidth = digits * fontSize * 0.62 + 10;
    final blameWidth = _annotate ? 170.0 : 0.0;
    _gutterWidth = blameWidth + 20 + numberWidth;
    final isPubspec = p.basename(doc.path) == 'pubspec.yaml';

    return Column(
      children: [
        if (doc.externalChange)
          _Banner(
            icon: Icons.sync_problem,
            color: c.warning,
            text: 'This file changed on disk while it had unsaved changes.',
            actions: [
              TextButton(
                onPressed: () => session.documents.reload(doc),
                child: const Text('Load the disk version'),
              ),
              TextButton(
                onPressed: () async {
                  final disk = await session.files.read(doc.path);
                  if (!context.mounted) return;
                  openDiffTab(
                    session,
                    title: '${doc.name} (disk ↔ yours)',
                    leftTitle: 'On disk',
                    rightTitle: 'Your changes',
                    left: disk.text,
                    right: doc.text,
                  );
                },
                child: const Text('Compare'),
              ),
              TextButton(
                onPressed: () {
                  doc.externalChange = false;
                  setState(() {});
                },
                child: const Text('Keep mine'),
              ),
            ],
          ),
        if (doc.readOnly)
          _Banner(
            icon: Icons.lock_outline,
            color: c.info,
            text: 'This file is large, so it opened read-only.',
          ),
        if (_hasConflicts && session.git.isRepo)
          _Banner(
            icon: Icons.call_merge,
            color: c.error,
            text: 'This file has merge conflicts.',
            actions: [
              TextButton(
                onPressed: () => openMergeTab(session, doc.path),
                child: const Text('Resolve…'),
              ),
            ],
          ),
        if (isPubspec)
          _Banner(
            icon: Icons.flutter_dash,
            color: c.primary,
            text: doc.dirty
                ? 'pubspec.yaml has unsaved changes.'
                : 'Flutter commands',
            actions: [
              TextButton(
                onPressed: () => runPubCommand(context, session, 'get'),
                child: const Text('Pub get'),
              ),
              TextButton(
                onPressed: () => runPubCommand(context, session, 'upgrade'),
                child: const Text('Pub upgrade'),
              ),
              TextButton(
                onPressed: () => runPubCommand(context, session, 'outdated'),
                child: const Text('Pub outdated'),
              ),
            ],
          ),
        Expanded(
          child: Listener(
            onPointerUp: (event) {
              if (HardwareKeyboard.instance.isControlPressed &&
                  event.kind == PointerDeviceKind.mouse) {
                // The tap moved the caret first; go to its declaration.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) unawaited(goToDefinition(context, session));
                });
              }
            },
            onPointerDown: (event) {
              if (event.buttons == kSecondaryMouseButton) {
                unawaited(_contextMenu(event.position));
              }
            },
            child: CodeEditor(
              key: _editorKey,
              controller: _view,
              scrollController: _scroll,
              findController: _find,
              focusNode: _focus,
              readOnly: doc.readOnly,
              wordWrap: settings.wordWrap,
              autocompleteSymbols: true,
              padding: const EdgeInsets.only(
                left: 6,
                top: 2,
                right: 6,
                bottom: 60,
              ),
              style: CodeEditorStyle(
                fontSize: fontSize,
                fontFamily: XType.code,
                fontFamilyFallback: const [
                  'Cascadia Mono',
                  'Consolas',
                  'Segoe UI',
                  'Arial',
                ],
                fontHeight: 1.5,
                textColor: c.textPrimary,
                backgroundColor: c.editor,
                selectionColor: c.selection.withValues(alpha: 0.75),
                highlightColor: c.warning.withValues(alpha: 0.28),
                cursorColor: c.primary,
                cursorLineColor: c.surfaceHover.withValues(alpha: 0.45),
                codeTheme: highlightThemeFor(doc.language, theme.syntax, c),
              ),
              leadingDivider: Container(width: 1, color: c.border),
              indicatorBuilder: (context, editing, chunk, notifier) {
                _indicator = notifier;
                return _Gutter(
                  notifier: notifier,
                  width: _gutterWidth,
                  numberWidth: numberWidth,
                  blameWidth: blameWidth,
                  fontSize: fontSize,
                  diagnostics: _diagnostics,
                  gitChanges: _gitChanges,
                  tests: _tests,
                  blame: _annotate ? _blame : null,
                  onGitMark: _gitMarkMenu,
                  onDiagnostic: (_) => unawaited(quickFix()),
                  onTest: (name) => unawaited(
                    runTests(context, session, path: doc.path, name: name),
                  ),
                );
              },
              findBuilder: (context, controller, readOnly) => FindPanel(
                controller: controller,
                readOnly: readOnly,
                onClose: _focus.requestFocus,
              ),
              shortcutsActivatorsBuilder: _IdeEditorShortcuts(
                services.ide.settings.keymap,
              ),
              shortcutOverrideActions: _overrides(),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _gitMarkMenu(LineChange change, Offset position) async {
    final base = _gitBase;
    if (base == null) return;
    // The lines as they were in HEAD, shown above the actions.
    final baseLines = base.split('\n');
    final old = baseLines
        .sublist(
          change.oldStart.clamp(0, baseLines.length),
          (change.oldStart + change.oldCount).clamp(0, baseLines.length),
        )
        .join('\n');
    final c = XTheme.of(context).colors;
    final choice = await showIdeMenu<String>(context, position, [
      PopupMenuItem<String>(
        enabled: false,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 180),
          padding: const EdgeInsets.all(XSpace.s2),
          color: change.kind == LineChangeKind.added
              ? c.success.withValues(alpha: 0.12)
              : c.error.withValues(alpha: 0.12),
          child: Text(
            change.kind == LineChangeKind.added
                ? 'New lines (not in HEAD)'
                : (old.isEmpty ? '(empty line)' : old),
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: XType.mono.copyWith(color: c.textPrimary),
          ),
        ),
      ),
      const PopupMenuDivider(),
      ideMenuItem('rollback', 'Rollback lines', icon: Icons.undo),
      ideMenuItem(
        'diff',
        'Show diff with HEAD',
        icon: Icons.difference_outlined,
      ),
      if (old.isNotEmpty)
        ideMenuItem('copy', 'Copy old text', icon: Icons.copy),
    ]);
    if (!mounted) return;
    if (choice == 'copy') {
      copyWithNotice(context, old, 'Old text copied');
    } else if (choice == 'rollback') {
      doc.applyEdits([revertEdit(change, base, doc.text)]);
    } else if (choice == 'diff') {
      openDiffTab(
        session,
        title: '${doc.name} (HEAD ↔ yours)',
        leftTitle: 'HEAD',
        rightTitle: 'Your version',
        left: base,
        right: doc.text,
        rightPath: doc.path,
        rightDocument: doc,
      );
    }
  }

  Future<void> _contextMenu(Offset position) async {
    final keymap = Services.of(context).ide.keymap;
    String? key(String id) => keymap.labelOf(id);
    final dart = doc.language == 'dart' && session.language.ready;
    final choice = await showIdeMenu<String>(context, position, [
      ideMenuItem(
        'cut',
        'Cut',
        icon: Icons.content_cut,
        shortcut: 'Ctrl+X',
        enabled: !doc.readOnly,
      ),
      ideMenuItem('copy', 'Copy', icon: Icons.copy, shortcut: 'Ctrl+C'),
      ideMenuItem(
        'paste',
        'Paste',
        icon: Icons.content_paste,
        shortcut: 'Ctrl+V',
        enabled: !doc.readOnly,
      ),
      const PopupMenuDivider(),
      if (dart) ...[
        ideMenuItem(
          'definition',
          'Go to declaration',
          icon: Icons.north_east,
          shortcut: key('code.definition'),
        ),
        ideMenuItem(
          'usages',
          'Find usages',
          icon: Icons.manage_search,
          shortcut: key('code.usages'),
        ),
        ideMenuItem(
          'rename',
          'Rename…',
          icon: Icons.drive_file_rename_outline,
          shortcut: key('code.rename'),
        ),
        ideMenuItem(
          'fix',
          'Show context actions',
          icon: Icons.lightbulb_outline,
          shortcut: key('code.quickFix'),
        ),
        ideMenuItem(
          'format',
          'Reformat code',
          icon: Icons.format_align_left,
          shortcut: key('code.format'),
        ),
        const PopupMenuDivider(),
      ],
      ideMenuItem(
        'comment',
        'Comment line',
        icon: Icons.code_off,
        shortcut: key('edit.commentLine'),
      ),
      if (session.git.isRepo)
        ideMenuItem(
          'annotate',
          _annotate ? 'Close annotations' : 'Annotate with git blame',
          icon: Icons.person_search_outlined,
        ),
      ideMenuItem('history', 'Local history…', icon: Icons.history),
      ideMenuItem('copyPath', 'Copy path', icon: Icons.link),
    ]);
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'cut':
        doc.controller.cut();
      case 'copy':
        unawaited(doc.controller.copy());
      case 'paste':
        doc.controller.paste();
      case 'definition':
        unawaited(goToDefinition(context, session));
      case 'usages':
        unawaited(findUsages(context, session));
      case 'rename':
        unawaited(renameSymbol(context, session));
      case 'fix':
        unawaited(quickFix());
      case 'format':
        unawaited(formatDocument(context, session));
      case 'comment':
        toggleLineComment(doc);
      case 'annotate':
        unawaited(toggleAnnotate());
      case 'history':
        unawaited(showLocalHistory(context, session, doc));
      case 'copyPath':
        copyWithNotice(context, doc.path, 'Path copied');
    }
  }
}

/// The editor's own shortcuts, adjusted so the IDE keymap wins (D4).
class _IdeEditorShortcuts extends CodeShortcutsActivatorsBuilder {
  const _IdeEditorShortcuts(this.preset);

  final KeymapPreset preset;
  static const _default = DefaultCodeShortcutsActivatorsBuilder();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    final vs = preset == KeymapPreset.vsCode;
    return switch (type) {
      // Saving, line delete/duplicate and comments go through IDE actions.
      CodeShortcutType.save ||
      CodeShortcutType.transposeCharacters ||
      CodeShortcutType.lineDelete ||
      CodeShortcutType.singleLineComment => null,
      CodeShortcutType.lineSelect => vs ? _default.build(type) : null,
      // Windows editors delete a word with Ctrl+Backspace / Ctrl+Delete.
      CodeShortcutType.lineDeleteForward ||
      CodeShortcutType.lineDeleteBackward => null,
      CodeShortcutType.wordDeleteBackward => const [
        SingleActivator(LogicalKeyboardKey.backspace, control: true),
      ],
      CodeShortcutType.wordDeleteForward => const [
        SingleActivator(LogicalKeyboardKey.delete, control: true),
      ],
      CodeShortcutType.redo => [
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ),
        if (vs) const SingleActivator(LogicalKeyboardKey.keyY, control: true),
      ],
      CodeShortcutType.replace => [
        SingleActivator(
          vs ? LogicalKeyboardKey.keyH : LogicalKeyboardKey.keyR,
          control: true,
        ),
      ],
      CodeShortcutType.lineMoveUp => [
        SingleActivator(LogicalKeyboardKey.arrowUp, alt: true, shift: !vs),
      ],
      CodeShortcutType.lineMoveDown => [
        SingleActivator(LogicalKeyboardKey.arrowDown, alt: true, shift: !vs),
      ],
      _ => _default.build(type),
    };
  }
}

/// Completion items, filtered by what was typed.
class _CompletionModel {
  _CompletionModel({
    required this.all,
    required this.line,
    required this.wordStart,
    required this.incomplete,
  });

  final List<LspCompletionItem> all;
  final int line;
  final int wordStart;
  final bool incomplete;
  List<LspCompletionItem> shown = const [];
  int index = 0;
  final ValueNotifier<int> changes = ValueNotifier(0);

  LspCompletionItem? get selected =>
      shown.isEmpty ? null : shown[index.clamp(0, shown.length - 1)];

  void filter(String prefix) {
    final lower = prefix.toLowerCase();
    final matches = <(LspCompletionItem, int)>[];
    for (final item in all) {
      final f = item.filter;
      final fl = f.toLowerCase();
      int? rank;
      if (prefix.isEmpty) {
        rank = 3;
      } else if (f.startsWith(prefix)) {
        rank = 0;
      } else if (fl.startsWith(lower)) {
        rank = 1;
      } else if (lower.length > 1 && fl.contains(lower)) {
        rank = 2;
      }
      if (rank != null) matches.add((item, rank));
    }
    matches.sort((a, b) {
      final byRank = a.$2.compareTo(b.$2);
      if (byRank != 0) return byRank;
      final sa = a.$1.sortText ?? a.$1.label;
      final sb = b.$1.sortText ?? b.$1.label;
      return sa.compareTo(sb);
    });
    shown = [for (final (item, _) in matches.take(200)) item];
    index = 0;
    changes.value++;
  }

  void move(int delta) {
    if (shown.isEmpty) return;
    index = (index + delta) % shown.length;
    if (index < 0) index += shown.length;
    changes.value++;
  }
}

class _CompletionPopup extends StatelessWidget {
  const _CompletionPopup({required this.model, required this.onAccept});

  final _CompletionModel model;
  final ValueChanged<LspCompletionItem> onAccept;

  static IconData _icon(CompletionKind kind) => switch (kind) {
    CompletionKind.method || CompletionKind.function => Icons.functions,
    CompletionKind.constructor => Icons.construction,
    CompletionKind.classKind || CompletionKind.struct => Icons.class_outlined,
    CompletionKind.enumKind || CompletionKind.enumMember => Icons.list_alt,
    CompletionKind.field || CompletionKind.property => Icons.data_object,
    CompletionKind.variable || CompletionKind.value => Icons.abc,
    CompletionKind.keyword => Icons.key,
    CompletionKind.module || CompletionKind.file => Icons.inventory_2_outlined,
    CompletionKind.constant => Icons.pin_outlined,
    _ => Icons.text_snippet_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Material(
      elevation: 10,
      color: c.surfaceElevated,
      borderRadius: BorderRadius.circular(XRadius.sm),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: c.border),
          borderRadius: BorderRadius.circular(XRadius.sm),
        ),
        child: ValueListenableBuilder<int>(
          valueListenable: model.changes,
          builder: (context, _, _) {
            final selected = model.selected;
            return Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    itemCount: model.shown.length,
                    itemExtent: 24,
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    itemBuilder: (context, i) {
                      final item = model.shown[i];
                      final active = i == model.index;
                      return InkWell(
                        onTap: () => onAccept(item),
                        child: Container(
                          color: active ? c.selection : null,
                          padding: const EdgeInsets.symmetric(
                            horizontal: XSpace.s2,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _icon(item.kind),
                                size: 14,
                                color: c.textMuted,
                              ),
                              const SizedBox(width: XSpace.s2),
                              Expanded(
                                child: Text(
                                  item.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: XType.mono.copyWith(
                                    color: active
                                        ? c.onSelection
                                        : c.textPrimary,
                                    decoration: item.deprecated
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                              ),
                              if (item.detail != null)
                                Flexible(
                                  child: Text(
                                    item.detail!,
                                    overflow: TextOverflow.ellipsis,
                                    style: XType.statusMeta.copyWith(
                                      color: c.textMuted,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (selected?.documentation case final docText?
                    when docText.isNotEmpty)
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 64),
                    padding: const EdgeInsets.all(XSpace.s2),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: c.border)),
                    ),
                    child: Text(
                      docText.replaceAll('```dart', '').replaceAll('```', ''),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: XType.support.copyWith(color: c.textSecondary),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The gutter: blame, git marks, problem icons, test arrows, line numbers.
///
/// It paints from the editor's line positions instead of rebuilding
/// widgets: the editor reports them during layout, and a rebuild there
/// would lay the editor out again (a frame loop).
class _Gutter extends StatefulWidget {
  const _Gutter({
    required this.notifier,
    required this.width,
    required this.numberWidth,
    required this.blameWidth,
    required this.fontSize,
    required this.diagnostics,
    required this.gitChanges,
    required this.tests,
    required this.blame,
    required this.onGitMark,
    required this.onDiagnostic,
    required this.onTest,
  });

  final CodeIndicatorValueNotifier notifier;
  final double width;
  final double numberWidth;
  final double blameWidth;
  final double fontSize;
  final List<LspDiagnostic> diagnostics;
  final List<LineChange> gitChanges;
  final List<(int, String?)> tests;
  final List<BlameLine>? blame;
  final void Function(LineChange change, Offset position) onGitMark;
  final void Function(LspDiagnostic diagnostic) onDiagnostic;
  final void Function(String? name) onTest;

  @override
  State<_Gutter> createState() => _GutterState();
}

class _GutterState extends State<_Gutter> {
  int? _hoverLine;

  int? _lineAt(double y) {
    for (final paragraph
        in widget.notifier.value?.paragraphs ??
            const <CodeLineRenderParagraph>[]) {
      if (y >= paragraph.offset.dy &&
          y < paragraph.offset.dy + paragraph.height) {
        return paragraph.index;
      }
    }
    return null;
  }

  LineChange? _changeAt(int line) => widget.gitChanges
      .where((g) => g.coversLine(line) && (g.count > 0 || g.start == line))
      .firstOrNull;

  String _tooltip() {
    final line = _hoverLine;
    if (line == null) return '';
    final parts = <String>[];
    final blame = widget.blame;
    if (blame != null && line < blame.length) {
      final b = blame[line];
      parts.add(
        b.uncommitted
            ? 'Not committed yet'
            : '${b.shortHash}  ${b.author}  ${b.time.toLocal().toString().substring(0, 16)}\n${b.summary}',
      );
    }
    final test = widget.tests.where((t) => t.$1 == line).firstOrNull;
    if (test != null) {
      parts.add(
        test.$2 == null ? 'Run all tests in this file' : 'Run "${test.$2}"',
      );
    }
    parts.addAll(
      widget.diagnostics
          .where((d) => d.range.start.line == line)
          .map((d) => d.message),
    );
    final change = _changeAt(line);
    if (change != null) {
      final kind = change.kind.name;
      parts.add(
        '${kind[0].toUpperCase()}${kind.substring(1)} since the last commit: click the bar for actions',
      );
    }
    return parts.join('\n');
  }

  void _tap(TapUpDetails details) {
    final line = _lineAt(details.localPosition.dy);
    if (line == null) return;
    final x = details.localPosition.dx;
    final markStart = widget.blameWidth;
    final barStart = widget.width - 4;
    if (x >= barStart - 2) {
      final change = _changeAt(line);
      if (change != null) widget.onGitMark(change, details.globalPosition);
      return;
    }
    if (x >= markStart && x < markStart + 18) {
      final test = widget.tests.where((t) => t.$1 == line).firstOrNull;
      if (test != null) {
        widget.onTest(test.$2);
        return;
      }
      final problem = widget.diagnostics
          .where((d) => d.range.start.line == line)
          .firstOrNull;
      if (problem != null) widget.onDiagnostic(problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final message = _tooltip();
    final painter = CustomPaint(
      size: Size(widget.width, double.infinity),
      painter: _GutterPainter(
        notifier: widget.notifier,
        colors: c,
        numberWidth: widget.numberWidth,
        blameWidth: widget.blameWidth,
        fontSize: widget.fontSize,
        diagnostics: widget.diagnostics,
        gitChanges: widget.gitChanges,
        tests: widget.tests,
        blame: widget.blame,
      ),
    );
    return MouseRegion(
      onHover: (event) {
        final line = _lineAt(event.localPosition.dy);
        if (line != _hoverLine) setState(() => _hoverLine = line);
      },
      onExit: (_) => setState(() => _hoverLine = null),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: _tap,
        child: Container(
          width: widget.width,
          color: c.editor,
          child: message.isEmpty
              ? painter
              : Tooltip(
                  message: message,
                  waitDuration: const Duration(milliseconds: 500),
                  child: painter,
                ),
        ),
      ),
    );
  }
}

class _GutterPainter extends CustomPainter {
  _GutterPainter({
    required this.notifier,
    required this.colors,
    required this.numberWidth,
    required this.blameWidth,
    required this.fontSize,
    required this.diagnostics,
    required this.gitChanges,
    required this.tests,
    required this.blame,
  }) : super(repaint: notifier);

  final CodeIndicatorValueNotifier notifier;
  final XColors colors;
  final double numberWidth;
  final double blameWidth;
  final double fontSize;
  final List<LspDiagnostic> diagnostics;
  final List<LineChange> gitChanges;
  final List<(int, String?)> tests;
  final List<BlameLine>? blame;

  final _text = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  );

  void _icon(
    Canvas canvas,
    IconData icon,
    Color color,
    double size,
    Offset at,
  ) {
    _text.text = TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        fontSize: size,
        color: color,
        height: 1,
      ),
    );
    _text.layout();
    _text.paint(canvas, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final value = notifier.value;
    if (value == null) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final worst = <int, int>{};
    for (final d in diagnostics) {
      final line = d.range.start.line;
      worst[line] = math.min(worst[line] ?? 9, d.severity.index);
    }
    final testLines = {for (final t in tests) t.$1};
    final barX = size.width - 4;
    for (final paragraph in value.paragraphs) {
      final line = paragraph.index;
      final top = paragraph.offset.dy;
      final height = paragraph.height;
      final lineHeight = paragraph.preferredLineHeight;
      final blameLines = blame;
      if (blameWidth > 0 && blameLines != null && line < blameLines.length) {
        final b = blameLines[line];
        final l = b.time.toLocal();
        _text.text = TextSpan(
          text: b.uncommitted
              ? 'Not committed'
              : '${l.year}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}  ${b.author}',
          style: TextStyle(
            fontFamily: XType.ui,
            fontSize: fontSize * 0.8,
            color: colors.textMuted,
          ),
        );
        _text.layout(maxWidth: blameWidth - 8);
        _text.paint(canvas, Offset(6, top + (lineHeight - _text.height) / 2));
      }
      final markX = blameWidth + 1;
      if (testLines.contains(line)) {
        _icon(
          canvas,
          Icons.play_arrow_rounded,
          colors.success,
          15,
          Offset(markX, top + (lineHeight - 15) / 2),
        );
      } else if (worst[line] case final severity?) {
        final (icon, color) = switch (severity) {
          0 => (Icons.error, colors.error),
          1 => (Icons.warning_amber_rounded, colors.warning),
          _ => (Icons.info_outline, colors.info),
        };
        _icon(
          canvas,
          icon,
          color,
          13,
          Offset(markX + 1, top + (lineHeight - 13) / 2),
        );
      }
      _text.text = TextSpan(
        text: '${line + 1}',
        style: TextStyle(
          fontFamily: XType.code,
          fontSize: fontSize * 0.88,
          color: line == value.focusedIndex
              ? colors.textPrimary
              : colors.textMuted,
        ),
      );
      _text.layout();
      _text.paint(
        canvas,
        Offset(
          blameWidth + 16 + numberWidth - _text.width,
          top + (lineHeight - _text.height) / 2,
        ),
      );
      final change = gitChanges
          .where((g) => g.coversLine(line) && (g.count > 0 || g.start == line))
          .firstOrNull;
      if (change != null) {
        final paint = Paint()
          ..color = switch (change.kind) {
            LineChangeKind.added => colors.success,
            LineChangeKind.modified => colors.info,
            LineChangeKind.deleted => colors.textMuted,
          };
        if (change.kind == LineChangeKind.deleted) {
          canvas.drawRect(Rect.fromLTWH(barX - 2, top - 1, 6, 3), paint);
        } else {
          canvas.drawRect(Rect.fromLTWH(barX, top, 3, height), paint);
        }
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GutterPainter old) =>
      old.diagnostics != diagnostics ||
      old.gitChanges != gitChanges ||
      old.tests != tests ||
      old.blame != blame ||
      old.colors != colors ||
      old.fontSize != fontSize ||
      old.numberWidth != numberWidth;
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.color,
    required this.text,
    this.actions = const [],
  });

  final IconData icon;
  final Color color;
  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s3, vertical: 2),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.12), c.toolbar),
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: XSpace.s2),
          Expanded(
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: XType.support.copyWith(color: c.textPrimary),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// Local history of [doc]: pick a snapshot to compare or restore.
Future<void> showLocalHistory(
  BuildContext context,
  ProjectSession session,
  Document doc,
) async {
  final history = session.history;
  if (history == null) {
    showIdeNotice(context, 'Local history is not kept in this build.');
    return;
  }
  final revisions = await history.revisions(doc.path);
  if (!context.mounted) return;
  if (revisions.isEmpty) {
    showIdeNotice(
      context,
      'No local history yet: a snapshot is kept each time you save.',
    );
    return;
  }
  final chosen = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('Local history: ${doc.name}'),
      children: [
        for (var i = 0; i < revisions.length && i < 60; i++)
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(i),
            child: Text(
              revisions[i].time.toLocal().toString().substring(0, 19),
            ),
          ),
      ],
    ),
  );
  if (chosen == null || !context.mounted) return;
  final text = await revisions[chosen].read();
  if (!context.mounted) return;
  openDiffTab(
    session,
    title: '${doc.name} (history ↔ now)',
    leftTitle:
        'Saved ${revisions[chosen].time.toLocal().toString().substring(0, 19)}',
    rightTitle: 'Now',
    left: text,
    right: doc.text,
    rightPath: doc.path,
    rightDocument: doc,
    onRestoreLeft: () => doc.applyEdits([
      TextRangeEdit(
        startLine: 0,
        startColumn: 0,
        endLine: doc.controller.lineCount - 1,
        endColumn:
            doc.controller.codeLines[doc.controller.lineCount - 1].length,
        newText: text,
      ),
    ]),
  );
}

/// The conflict state of [text], for the merge tool.
bool hasConflictMarkers(String text) => parseConflicts(text).isNotEmpty;
