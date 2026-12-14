import 'package:diff_match_patch/diff_match_patch.dart' as dmp;

import '../workspace/documents.dart';

/// Line diffs for the gutter marks, the diff viewer and "revert this
/// change" (spec 044 §3.7). Built on diff_match_patch (Apache-2.0).
enum DiffOp { equal, delete, insert }

/// A run of lines: equal in both, deleted from old, or inserted in new.
class DiffBlock {
  const DiffBlock(
    this.op,
    this.oldStart,
    this.oldCount,
    this.newStart,
    this.newCount,
  );
  final DiffOp op;
  final int oldStart;
  final int oldCount;
  final int newStart;
  final int newCount;
}

List<String> _lines(String text) => text.isEmpty ? const [] : text.split('\n');

/// The line blocks that turn [oldText] into [newText].
List<DiffBlock> diffLines(String oldText, String newText) {
  final oldLines = _lines(oldText);
  final newLines = _lines(newText);
  final codes = <String, int>{};
  var next = 1;
  String encode(List<String> lines) {
    final units = <int>[];
    for (final line in lines) {
      var code = codes[line];
      if (code == null) {
        if (next == 0xD800) next = 0xE000; // Skip the surrogate range.
        code = next++;
        codes[line] = code;
      }
      units.add(code);
    }
    return String.fromCharCodes(units);
  }

  final a = encode(oldLines);
  final b = encode(newLines);
  if (next > 0xFFFF) return _fallback(oldLines.length, newLines.length);
  final diffs = dmp.diff(a, b, checklines: false, timeout: 2);
  final blocks = <DiffBlock>[];
  var o = 0, n = 0;
  for (final d in diffs) {
    final count = d.text.length;
    if (count == 0) continue;
    switch (d.operation) {
      case dmp.DIFF_EQUAL:
        blocks.add(DiffBlock(DiffOp.equal, o, count, n, count));
        o += count;
        n += count;
      case dmp.DIFF_DELETE:
        blocks.add(DiffBlock(DiffOp.delete, o, count, n, 0));
        o += count;
      case dmp.DIFF_INSERT:
        blocks.add(DiffBlock(DiffOp.insert, o, 0, n, count));
        n += count;
    }
  }
  return blocks;
}

/// Too many distinct lines to encode: everything changed.
List<DiffBlock> _fallback(int oldCount, int newCount) => [
  if (oldCount > 0) DiffBlock(DiffOp.delete, 0, oldCount, 0, 0),
  if (newCount > 0) DiffBlock(DiffOp.insert, oldCount, 0, 0, newCount),
];

enum LineChangeKind { added, modified, deleted }

/// A gutter mark: new lines [start, start + count) changed from old lines
/// [oldStart, oldStart + oldCount). A deletion has count 0 and sits above
/// line [start].
class LineChange {
  const LineChange(
    this.kind,
    this.start,
    this.count,
    this.oldStart,
    this.oldCount,
  );
  final LineChangeKind kind;
  final int start;
  final int count;
  final int oldStart;
  final int oldCount;

  bool coversLine(int line) => count == 0
      ? line == start || line == start - 1
      : line >= start && line < start + count;
}

/// The gutter marks for [newText] compared with [baseText].
List<LineChange> lineChanges(String baseText, String newText) {
  final blocks = diffLines(baseText, newText);
  final changes = <LineChange>[];
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    if (b.op == DiffOp.equal) continue;
    if (b.op == DiffOp.delete &&
        i + 1 < blocks.length &&
        blocks[i + 1].op == DiffOp.insert) {
      final ins = blocks[i + 1];
      changes.add(
        LineChange(
          LineChangeKind.modified,
          ins.newStart,
          ins.newCount,
          b.oldStart,
          b.oldCount,
        ),
      );
      i++;
    } else if (b.op == DiffOp.insert) {
      changes.add(
        LineChange(LineChangeKind.added, b.newStart, b.newCount, b.oldStart, 0),
      );
    } else {
      changes.add(
        LineChange(
          LineChangeKind.deleted,
          b.newStart,
          0,
          b.oldStart,
          b.oldCount,
        ),
      );
    }
  }
  return changes;
}

/// The edit that puts the old lines of [change] back (from [baseText]).
TextRangeEdit revertEdit(LineChange change, String baseText, String newText) {
  final oldLines = _lines(baseText);
  final old = oldLines.sublist(
    change.oldStart.clamp(0, oldLines.length),
    (change.oldStart + change.oldCount).clamp(0, oldLines.length),
  );
  final newLineCount = _lines(newText).length;
  if (change.count == 0) {
    // Re-insert deleted lines above `start`.
    if (change.start >= newLineCount) {
      final last = newLineCount == 0 ? 0 : newLineCount - 1;
      final lastLength = newLineCount == 0 ? 0 : _lines(newText)[last].length;
      return TextRangeEdit(
        startLine: last,
        startColumn: lastLength,
        endLine: last,
        endColumn: lastLength,
        newText: '${newLineCount == 0 ? '' : '\n'}${old.join('\n')}',
      );
    }
    return TextRangeEdit(
      startLine: change.start,
      startColumn: 0,
      endLine: change.start,
      endColumn: 0,
      newText: '${old.join('\n')}\n',
    );
  }
  final endLine = change.start + change.count;
  if (endLine >= newLineCount) {
    // The change runs to the end of the file.
    final lines = _lines(newText);
    final last = lines.length - 1;
    return TextRangeEdit(
      startLine: change.start,
      startColumn: 0,
      endLine: last,
      endColumn: lines[last].length,
      newText: old.join('\n'),
    );
  }
  return TextRangeEdit(
    startLine: change.start,
    startColumn: 0,
    endLine: endLine,
    endColumn: 0,
    newText: old.isEmpty ? '' : '${old.join('\n')}\n',
  );
}

enum RowKind { equal, delete, insert, change }

/// One row of the side-by-side diff viewer: an old line, a new line, or
/// both. Line numbers are 0-based.
class DiffRow {
  const DiffRow(this.kind, this.oldLine, this.newLine);
  final RowKind kind;
  final int? oldLine;
  final int? newLine;
}

List<DiffRow> sideBySideRows(String oldText, String newText) {
  final blocks = diffLines(oldText, newText);
  final rows = <DiffRow>[];
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    switch (b.op) {
      case DiffOp.equal:
        for (var k = 0; k < b.oldCount; k++) {
          rows.add(DiffRow(RowKind.equal, b.oldStart + k, b.newStart + k));
        }
      case DiffOp.delete:
        final ins = i + 1 < blocks.length && blocks[i + 1].op == DiffOp.insert
            ? blocks[++i]
            : null;
        final paired = ins == null
            ? 0
            : (b.oldCount < ins.newCount ? b.oldCount : ins.newCount);
        for (var k = 0; k < paired; k++) {
          rows.add(DiffRow(RowKind.change, b.oldStart + k, ins!.newStart + k));
        }
        for (var k = paired; k < b.oldCount; k++) {
          rows.add(DiffRow(RowKind.delete, b.oldStart + k, null));
        }
        if (ins != null) {
          for (var k = paired; k < ins.newCount; k++) {
            rows.add(DiffRow(RowKind.insert, null, ins.newStart + k));
          }
        }
      case DiffOp.insert:
        for (var k = 0; k < b.newCount; k++) {
          rows.add(DiffRow(RowKind.insert, null, b.newStart + k));
        }
    }
  }
  return rows;
}

/// A piece of a line in a word-level diff.
class WordSegment {
  const WordSegment(this.text, {this.changed = false});
  final String text;
  final bool changed;
}

/// Word-level highlights for a changed line pair: (old pieces, new pieces).
(List<WordSegment>, List<WordSegment>) wordDiff(
  String oldLine,
  String newLine,
) {
  final diffs = dmp.diff(oldLine, newLine, timeout: 0.2);
  dmp.cleanupSemantic(diffs);
  final oldSegments = <WordSegment>[];
  final newSegments = <WordSegment>[];
  for (final d in diffs) {
    switch (d.operation) {
      case dmp.DIFF_EQUAL:
        oldSegments.add(WordSegment(d.text));
        newSegments.add(WordSegment(d.text));
      case dmp.DIFF_DELETE:
        oldSegments.add(WordSegment(d.text, changed: true));
      case dmp.DIFF_INSERT:
        newSegments.add(WordSegment(d.text, changed: true));
    }
  }
  return (oldSegments, newSegments);
}
