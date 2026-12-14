import 'package:xterm/xterm.dart';

import '../run/output_links.dart';

/// A link found in the terminal screen: a file reference or a web address.
class TerminalLink {
  const TerminalLink(this.link, {required this.web, required this.cells});

  final OutputLink link;

  /// `http(s)://` rather than a file.
  final bool web;

  /// Where it is on screen: absolute buffer rows, one range per row.
  final List<({int row, int start, int end})> cells;
}

/// The text of the logical line that buffer row [y] belongs to (wrapped rows
/// joined), one character per cell so that string index = cell index.
({String text, int firstRow, int width}) logicalLine(Terminal terminal, int y) {
  final lines = terminal.buffer.lines;
  final width = terminal.viewWidth;
  var first = y.clamp(0, lines.length - 1);
  while (first > 0 && lines[first].isWrapped) {
    first--;
  }
  var last = first;
  while (last + 1 < lines.length && lines[last + 1].isWrapped) {
    last++;
  }
  final text = StringBuffer();
  for (var row = first; row <= last; row++) {
    final line = lines[row];
    for (var x = 0; x < width; x++) {
      final code = x < line.length ? line.getCodePoint(x) : 0;
      // Empty and wide-char continuation cells are spaces; characters
      // outside the BMP would take two code units, so they become '?'.
      text.writeCharCode(code == 0 ? 0x20 : (code > 0xFFFF ? 0x3F : code));
    }
  }
  return (text: text.toString(), firstRow: first, width: width);
}

/// The links in the logical line around buffer row [y].
List<TerminalLink> linksInLine(Terminal terminal, int y) {
  final line = logicalLine(terminal, y);
  if (line.width <= 0) return const [];
  final web = findWebLinks(line.text);
  final found = [
    for (final l in web) (l, true),
    for (final l in findLinks(line.text))
      // A path inside a URL (".../main.dart") belongs to the URL.
      if (!web.any((w) => l.start < w.end && l.end > w.start)) (l, false),
  ];
  return [
    for (final (link, web) in found)
      TerminalLink(
        link,
        web: web,
        cells: [
          for (
            var i = link.start ~/ line.width;
            i <= (link.end - 1) ~/ line.width;
            i++
          )
            (
              row: line.firstRow + i,
              start: i == link.start ~/ line.width
                  ? link.start % line.width
                  : 0,
              end: i == (link.end - 1) ~/ line.width
                  ? (link.end - 1) % line.width + 1
                  : line.width,
            ),
        ],
      ),
  ];
}

/// The link under [offset] (a cell from a tap), if any.
TerminalLink? linkAt(Terminal terminal, CellOffset offset) {
  if (terminal.buffer.lines.length == 0) return null;
  for (final link in linksInLine(terminal, offset.y)) {
    for (final c in link.cells) {
      if (c.row == offset.y && offset.x >= c.start && offset.x < c.end) {
        return link;
      }
    }
  }
  return null;
}

/// Every link in buffer rows [from]..[to] (inclusive), each logical line
/// once.
List<TerminalLink> linksInRows(Terminal terminal, int from, int to) {
  final lines = terminal.buffer.lines;
  if (lines.length == 0) return const [];
  final result = <TerminalLink>[];
  var row = from.clamp(0, lines.length - 1);
  final end = to.clamp(0, lines.length - 1);
  while (row <= end) {
    final line = logicalLine(terminal, row);
    result.addAll(linksInLine(terminal, line.firstRow));
    final rows = line.width <= 0 ? 1 : line.text.length ~/ line.width;
    row = line.firstRow + (rows < 1 ? 1 : rows);
  }
  return result;
}
