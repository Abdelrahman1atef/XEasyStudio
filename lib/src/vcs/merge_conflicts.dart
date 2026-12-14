/// Merge-conflict regions in a file (`<<<<<<<` … `=======` … `>>>>>>>`, with
/// an optional `|||||||` base part) and their resolution (spec 044 §3.7).
library;

class ConflictRegion {
  const ConflictRegion({
    required this.startLine,
    required this.endLine,
    required this.ours,
    required this.theirs,
    this.base,
    this.oursLabel = '',
    this.theirsLabel = '',
  });

  /// 0-based lines of the `<<<<<<<` and `>>>>>>>` markers.
  final int startLine;
  final int endLine;
  final List<String> ours;
  final List<String>? base;
  final List<String> theirs;
  final String oursLabel;
  final String theirsLabel;
}

enum ConflictChoice { ours, theirs, both, base }

List<ConflictRegion> parseConflicts(String text) {
  final lines = text.split('\n');
  final regions = <ConflictRegion>[];
  var i = 0;
  while (i < lines.length) {
    if (!lines[i].startsWith('<<<<<<<')) {
      i++;
      continue;
    }
    final start = i;
    final oursLabel = lines[i].substring(7).trim();
    final ours = <String>[];
    List<String>? base;
    final theirs = <String>[];
    var part = 0; // 0 ours, 1 base, 2 theirs
    var end = -1;
    for (i = start + 1; i < lines.length; i++) {
      final line = lines[i];
      if (part == 0 && line.startsWith('|||||||')) {
        part = 1;
        base = [];
      } else if (part < 2 && line.startsWith('=======')) {
        part = 2;
      } else if (part == 2 && line.startsWith('>>>>>>>')) {
        end = i;
        regions.add(
          ConflictRegion(
            startLine: start,
            endLine: end,
            ours: ours,
            base: base,
            theirs: theirs,
            oursLabel: oursLabel,
            theirsLabel: line.substring(7).trim(),
          ),
        );
        break;
      } else {
        (part == 0 ? ours : (part == 1 ? base! : theirs)).add(line);
      }
    }
    if (end < 0) break; // An unfinished region: leave the rest alone.
    i = end + 1;
  }
  return regions;
}

/// [text] with the region at [index] resolved by [choice].
String resolveConflict(String text, int index, ConflictChoice choice) {
  final regions = parseConflicts(text);
  if (index < 0 || index >= regions.length) return text;
  final region = regions[index];
  final lines = text.split('\n');
  final replacement = switch (choice) {
    ConflictChoice.ours => region.ours,
    ConflictChoice.theirs => region.theirs,
    ConflictChoice.both => [...region.ours, ...region.theirs],
    ConflictChoice.base => region.base ?? region.ours,
  };
  lines.replaceRange(region.startLine, region.endLine + 1, replacement);
  return lines.join('\n');
}

/// [text] with every region resolved by [choice].
String resolveAll(String text, ConflictChoice choice) {
  var result = text;
  while (parseConflicts(result).isNotEmpty) {
    final next = resolveConflict(result, 0, choice);
    if (next == result) break;
    result = next;
  }
  return result;
}
