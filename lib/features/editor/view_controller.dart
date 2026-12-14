// Adapted from re_editor 0.10.0 (lib/src/_code_line.dart,
// _CodeLineEditingControllerDelegate). MIT License, Copyright (c) 2024
// Reqable; see the re_editor entry in the app's third-party notices.
//
// Changed here: each editor view gets its own wrapper around a
// document's shared controller, with its own listeners, so two editors of
// one file (split view) or an editor rebuilt in the same frame do not
// notify each other during build, and the editor the user works in binds
// the shared controller to its layout.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';

/// One editor view's handle on a document's [CodeLineEditingController].
class EditorViewController implements CodeLineEditingController {
  EditorViewController(this._delegate) {
    _delegate.addListener(_forward);
    (_views[_delegate] ??= []).add(this);
  }

  /// The live views of each shared controller.
  static final Map<CodeLineEditingController, List<EditorViewController>>
  _views = {};

  final CodeLineEditingController _delegate;
  final List<ui.VoidCallback> _listeners = [];
  GlobalKey? _editorKey;
  bool _disposed = false;

  /// The document's shared controller.
  CodeLineEditingController get delegate => _delegate;

  void _forward() {
    if (_disposed) return;
    for (final listener in List.of(_listeners)) {
      if (!_listeners.contains(listener)) continue;
      // Like ChangeNotifier: one failing listener does not stop the rest.
      try {
        listener();
      } on Object catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'code editor',
            context: ErrorDescription('while notifying an editor view'),
          ),
        );
      }
    }
  }

  /// Makes the shared controller measure lines with this view's editor
  /// (the one the user is in), for the cursor moves that need its layout.
  void takeOver() {
    final key = _editorKey;
    if (key != null && key.currentContext != null) _delegate.bindEditor(key);
  }

  @override
  CodeLines get codeLines => _delegate.codeLines;

  @override
  set codeLines(CodeLines value) {
    _delegate.codeLines = value;
  }

  @override
  ui.TextRange get composing => _delegate.composing;

  @override
  set composing(ui.TextRange value) {
    _delegate.composing = value;
  }

  @override
  CodeLineSelection get selection => _delegate.selection;

  @override
  set selection(CodeLineSelection value) {
    _delegate.selection = value;
  }

  @override
  String get text => _delegate.text;

  @override
  set text(String value) {
    _delegate.text = value;
  }

  @override
  CodeLineEditingValue get value => _delegate.value;

  @override
  set value(CodeLineEditingValue value) {
    _delegate.value = value;
  }

  @override
  void addListener(ui.VoidCallback listener) {
    _listeners.add(listener);
  }

  @override
  void applyIndent() {
    _delegate.applyIndent();
  }

  @override
  void applyNewLine() {
    _delegate.applyNewLine();
  }

  @override
  void applyOutdent() {
    _delegate.applyOutdent();
  }

  @override
  CodeLine get baseLine => _delegate.baseLine;

  @override
  void bindEditor(GlobalKey<State<StatefulWidget>> key) {
    _editorKey = key;
    _delegate.bindEditor(key);
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    required int index,
    required TextSpan textSpan,
    required TextStyle style,
  }) {
    return _delegate.buildTextSpan(
      context: context,
      index: index,
      textSpan: textSpan,
      style: style,
    );
  }

  @override
  bool get canRedo => _delegate.canRedo;

  @override
  bool get canUndo => _delegate.canUndo;

  @override
  void cancelSelection() {
    _delegate.cancelSelection();
  }

  @override
  void clearComposing() {
    _delegate.clearComposing();
  }

  @override
  void clearHistory() {
    _delegate.clearHistory();
  }

  @override
  void collapseChunk(int index, int end) {
    _delegate.collapseChunk(index, end);
  }

  @override
  Future<void> copy() => _delegate.copy();

  @override
  void cut() {
    _delegate.cut();
  }

  @override
  void deleteBackward() {
    _delegate.deleteBackward();
  }

  @override
  void deleteForward() {
    _delegate.deleteForward();
  }

  @override
  void deleteWordBackward() {
    _delegate.deleteWordBackward();
  }

  @override
  void deleteWordForward() {
    _delegate.deleteWordForward();
  }

  @override
  void deleteLineForward() {
    _delegate.deleteLineForward();
  }

  @override
  void deleteLineBackward() {
    _delegate.deleteLineBackward();
  }

  @override
  void deleteSelection() {
    _delegate.deleteSelection();
  }

  @override
  void deleteSelectionLines([bool keepExtentOffset = true]) {
    _delegate.deleteSelectionLines(keepExtentOffset);
  }

  /// Lets go of the shared controller; the document owns and disposes it.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _listeners.clear();
    _delegate.removeListener(_forward);
    // Hand the shared controller to a view that is still open.
    final views = _views[_delegate];
    views?.remove(this);
    if (views == null || views.isEmpty) {
      _views.remove(_delegate);
    } else {
      views.last.takeOver();
    }
  }

  @override
  void edit(TextEditingValue newValue) {
    _delegate.edit(newValue);
  }

  @override
  CodeLine get endLine => _delegate.endLine;

  @override
  void expandChunk(int index) {
    _delegate.expandChunk(index);
  }

  @override
  void extendSelection(AxisDirection direction) {
    _delegate.extendSelection(direction);
  }

  @override
  void extendSelectionToLineEnd() {
    _delegate.extendSelectionToLineEnd();
  }

  @override
  void extendSelectionToLineStart() {
    _delegate.extendSelectionToLineStart();
  }

  @override
  void extendSelectionToPageEnd() {
    _delegate.extendSelectionToPageEnd();
  }

  @override
  void extendSelectionToPageStart() {
    _delegate.extendSelectionToPageStart();
  }

  @override
  void extendSelectionToWordBoundaryBackward() {
    _delegate.extendSelectionToWordBoundaryBackward();
  }

  @override
  void extendSelectionToWordBoundaryForward() {
    _delegate.extendSelectionToWordBoundaryForward();
  }

  @override
  CodeLine get extentLine => _delegate.extentLine;

  @override
  bool get hasListeners => _listeners.isNotEmpty;

  @override
  int index2lineIndex(int index) {
    return _delegate.index2lineIndex(index);
  }

  @override
  bool get isAllSelected => _delegate.isAllSelected;

  @override
  bool get isComposing => _delegate.isComposing;

  @override
  bool get isEmpty => _delegate.isEmpty;

  @override
  int get lineCount => _delegate.lineCount;

  @override
  CodeLineIndex lineIndex2Index(int lineIndex) {
    return _delegate.lineIndex2Index(lineIndex);
  }

  @override
  void makeCursorCenterIfInvisible() {
    _delegate.makeCursorCenterIfInvisible();
  }

  @override
  void makeCursorVisible() {
    _delegate.makeCursorVisible();
  }

  @override
  void makePositionCenterIfInvisible(CodeLinePosition position) {
    _delegate.makePositionCenterIfInvisible(position);
  }

  @override
  void makePositionVisible(CodeLinePosition position) {
    _delegate.makePositionVisible(position);
  }

  @override
  void moveCursor(AxisDirection direction) {
    _delegate.moveCursor(direction);
  }

  @override
  void moveCursorToLineEnd() {
    _delegate.moveCursorToLineEnd();
  }

  @override
  void moveCursorToLineStart() {
    _delegate.moveCursorToLineStart();
  }

  @override
  void moveCursorToPageDown() {
    _delegate.moveCursorToPageDown();
  }

  @override
  void moveCursorToPageEnd() {
    _delegate.moveCursorToPageEnd();
  }

  @override
  void moveCursorToPageStart() {
    _delegate.moveCursorToPageStart();
  }

  @override
  void moveCursorToPageUp() {
    _delegate.moveCursorToPageUp();
  }

  @override
  void moveCursorToWordBoundaryBackward() {
    _delegate.moveCursorToWordBoundaryBackward();
  }

  @override
  void moveCursorToWordBoundaryForward() {
    _delegate.moveCursorToWordBoundaryForward();
  }

  @override
  void moveSelectionLinesDown() {
    _delegate.moveSelectionLinesDown();
  }

  @override
  void moveSelectionLinesUp() {
    _delegate.moveSelectionLinesUp();
  }

  @override
  void forceRepaint() {
    _delegate.forceRepaint();
  }

  /// Only this view's listeners: an editor that just mounted must not make
  /// the document's other editors rebuild in the middle of a build.
  @override
  void notifyListeners() => _forward();

  @override
  CodeLineOptions get options => _delegate.options;

  @override
  void paste() {
    _delegate.paste();
  }

  @override
  CodeLineEditingValue? get preValue => _delegate.preValue;

  @override
  CodeLineSelection get unfoldLineSelection => _delegate.unfoldLineSelection;

  @override
  void redo() {
    _delegate.redo();
  }

  @override
  void removeListener(ui.VoidCallback listener) {
    _listeners.remove(listener);
  }

  @override
  void replaceAll(Pattern pattern, String replacement) {
    _delegate.replaceAll(pattern, replacement);
  }

  @override
  void replaceSelection(String replacement, [CodeLineSelection? selection]) {
    _delegate.replaceSelection(replacement, selection);
  }

  @override
  void runRevocableOp(ui.VoidCallback op) {
    _delegate.runRevocableOp(op);
  }

  @override
  void selectAll() {
    _delegate.selectAll();
  }

  @override
  void selectLine(int index) {
    _delegate.selectLine(index);
  }

  @override
  void selectLines(int base, int extent) {
    _delegate.selectLines(base, extent);
  }

  @override
  String get selectedText => _delegate.selectedText;

  @override
  CodeLine get startLine => _delegate.startLine;

  @override
  set textAsync(String value) {
    _delegate.textAsync = value;
  }

  @override
  void transposeCharacters() {
    _delegate.transposeCharacters();
  }

  @override
  void undo() {
    _delegate.undo();
  }
}
