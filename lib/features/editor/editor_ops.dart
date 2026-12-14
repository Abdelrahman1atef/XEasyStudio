import 'package:re_editor/re_editor.dart';

import '../../src/workspace/documents.dart';

/// Line operations on a document (spec 044 §3.1), as undoable edits.

String? lineCommentFor(String language) => switch (language) {
  'dart' ||
  'swift' ||
  'objectivec' ||
  'kotlin' ||
  'java' ||
  'javascript' ||
  'typescript' ||
  'cpp' ||
  'gradle' ||
  'css' => '//',
  'yaml' ||
  'ruby' ||
  'bash' ||
  'powershell' ||
  'properties' ||
  'makefile' ||
  'cmake' ||
  'dockerfile' => '#',
  'sql' => '--',
  'dos' => 'REM',
  _ => null,
};

(int, int) _selectedLines(Document doc) {
  final s = doc.controller.selection;
  var start = s.startIndex;
  var end = s.endIndex;
  // A selection ending at column 0 of a line does not include that line.
  if (end > start && s.endOffset == 0) end--;
  return (start, end);
}

/// Comments or uncomments the selected lines.
void toggleLineComment(Document doc) {
  final marker = lineCommentFor(doc.language);
  if (marker == null || doc.readOnly) return;
  final (start, end) = _selectedLines(doc);
  final lines = [
    for (var i = start; i <= end; i++) doc.controller.codeLines[i].text,
  ];
  final nonEmpty = lines.where((l) => l.trim().isNotEmpty).toList();
  final allCommented =
      nonEmpty.isNotEmpty &&
      nonEmpty.every((l) => l.trimLeft().startsWith(marker));
  final indent = nonEmpty.isEmpty
      ? 0
      : nonEmpty
            .map((l) => l.length - l.trimLeft().length)
            .reduce((a, b) => a < b ? a : b);
  final edits = <TextRangeEdit>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    if (allCommented) {
      final at = line.indexOf(marker);
      final removeSpace =
          line.length > at + marker.length && line[at + marker.length] == ' ';
      edits.add(
        TextRangeEdit(
          startLine: start + i,
          startColumn: at,
          endLine: start + i,
          endColumn: at + marker.length + (removeSpace ? 1 : 0),
          newText: '',
        ),
      );
    } else {
      edits.add(
        TextRangeEdit(
          startLine: start + i,
          startColumn: indent,
          endLine: start + i,
          endColumn: indent,
          newText: '$marker ',
        ),
      );
    }
  }
  final before = doc.controller.selection;
  doc.applyEdits(edits);
  final delta = allCommented ? -(marker.length + 1) : marker.length + 1;
  final caretLine = before.extentIndex;
  final newColumn = (before.extentOffset + delta).clamp(
    0,
    doc.controller.codeLines[caretLine].length,
  );
  doc.controller.selection = CodeLineSelection.collapsed(
    index: caretLine,
    offset: newColumn,
  );
}

/// Duplicates the selected lines below themselves.
void duplicateLines(Document doc) {
  if (doc.readOnly) return;
  final (start, end) = _selectedLines(doc);
  final text = [
    for (var i = start; i <= end; i++) doc.controller.codeLines[i].text,
  ].join('\n');
  final endLength = doc.controller.codeLines[end].length;
  final caret = doc.caret;
  doc.applyEdits(
    [
      TextRangeEdit(
        startLine: end,
        startColumn: endLength,
        endLine: end,
        endColumn: endLength,
        newText: '\n$text',
      ),
    ],
    caretAfter: (line: caret.line + (end - start + 1), column: caret.column),
  );
}

/// The identifier around the caret, with its start column.
({String word, int start})? wordAtCaret(Document doc) {
  final caret = doc.caret;
  final text = doc.controller.codeLines[caret.line].text;
  bool isWord(int i) {
    if (i < 0 || i >= text.length) return false;
    final c = text.codeUnitAt(i);
    return (c >= 48 && c <= 57) ||
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        c == 95 ||
        c == 36;
  }

  var start = caret.column;
  while (isWord(start - 1)) {
    start--;
  }
  var end = caret.column;
  while (isWord(end)) {
    end++;
  }
  if (start == end) return null;
  return (word: text.substring(start, end), start: start);
}

/// The identifier characters just before the caret (the completion prefix).
({String prefix, int start}) prefixAtCaret(Document doc) {
  final caret = doc.caret;
  final text = doc.controller.codeLines[caret.line].text;
  var start = caret.column.clamp(0, text.length);
  while (start > 0) {
    final c = text.codeUnitAt(start - 1);
    final word =
        (c >= 48 && c <= 57) ||
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        c == 95 ||
        c == 36;
    if (!word) break;
    start--;
  }
  return (
    prefix: text.substring(start, caret.column.clamp(0, text.length)),
    start: start,
  );
}
