import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'text_codec.dart';

/// What Find in Files looks for (spec 044 §3.3).
class SearchQuery {
  const SearchQuery(
    this.pattern, {
    this.regex = false,
    this.caseSensitive = false,
    this.wholeWord = false,
    this.fileMask = '',
    this.folder = '',
  });

  final String pattern;
  final bool regex;
  final bool caseSensitive;
  final bool wholeWord;

  /// Comma-separated globs such as `*.dart, *.yaml`; empty means all files.
  final String fileMask;

  /// A folder (relative, `/`) to search in; empty means the whole project.
  final String folder;

  /// The pattern as a [RegExp]; throws [FormatException] for a bad regex.
  RegExp toRegExp() {
    var source = regex ? pattern : RegExp.escape(pattern);
    if (wholeWord) source = r'\b' + source + r'\b';
    return RegExp(source, caseSensitive: caseSensitive, multiLine: true);
  }

  /// Whether [relativePath] passes [folder] and [fileMask].
  bool includes(String relativePath) {
    if (folder.isNotEmpty) {
      final prefix = folder.endsWith('/') ? folder : '$folder/';
      if (!relativePath.toLowerCase().startsWith(prefix.toLowerCase())) {
        return false;
      }
    }
    final masks = [for (final m in fileMask.split(',')) m.trim()]
        .where((m) => m.isNotEmpty)
        .toList();
    if (masks.isEmpty) return true;
    final name = p.posix.basename(relativePath);
    return masks.any((m) => globToRegExp(m).hasMatch(name));
  }
}

/// `*.dart` → a [RegExp] for file names (`*`, `?` and literal text).
RegExp globToRegExp(String glob) {
  final buffer = StringBuffer('^');
  for (final ch in glob.split('')) {
    buffer.write(switch (ch) {
      '*' => '.*',
      '?' => '.',
      _ => RegExp.escape(ch),
    });
  }
  buffer.write(r'$');
  return RegExp(buffer.toString(), caseSensitive: false);
}

/// One hit.
class SearchMatch {
  const SearchMatch({
    required this.path,
    required this.line,
    required this.column,
    required this.length,
    required this.lineText,
  });

  /// Relative path with `/`.
  final String path;

  /// 0-based line and column (in UTF-16 units).
  final int line;
  final int column;
  final int length;
  final String lineText;
}

class SearchResult {
  const SearchResult(this.matches, {this.truncated = false, this.error});

  final List<SearchMatch> matches;
  final bool truncated;

  /// A bad regex, for example.
  final String? error;
}

abstract final class TextSearch {
  static const maxMatches = 5000;

  /// Files larger than this are skipped.
  static const maxFileBytes = 2 * 1024 * 1024;

  /// Searches [files] (relative to [root]) in a background isolate.
  /// [overrides] holds unsaved editor text by relative path.
  static Future<SearchResult> run(
    String root,
    List<String> files,
    SearchQuery query, {
    Map<String, String> overrides = const {},
  }) => Isolate.run(() => runSync(root, files, query, overrides: overrides));

  static SearchResult runSync(
    String root,
    List<String> files,
    SearchQuery query, {
    Map<String, String> overrides = const {},
  }) {
    if (query.pattern.isEmpty) return const SearchResult([]);
    final RegExp re;
    try {
      re = query.toRegExp();
    } on FormatException catch (e) {
      return SearchResult(
        const [],
        error: 'Bad regular expression: ${e.message}',
      );
    }
    final matches = <SearchMatch>[];
    for (final relative in files) {
      if (!query.includes(relative)) continue;
      String? text = overrides[relative];
      if (text == null) {
        final file = File(p.join(root, relative));
        try {
          if (file.lengthSync() > maxFileBytes) continue;
          final decoded = TextCodec.decode(file.readAsBytesSync());
          if (decoded.binary) continue;
          text = decoded.text;
        } on FileSystemException {
          continue;
        }
      }
      if (!_find(relative, text, re, matches)) {
        return SearchResult(matches, truncated: true);
      }
    }
    return SearchResult(matches);
  }

  /// Adds the matches in [text]; false once [maxMatches] is reached.
  static bool _find(
    String path,
    String text,
    RegExp re,
    List<SearchMatch> out,
  ) {
    final lineStarts = <int>[0];
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) lineStarts.add(i + 1);
    }
    for (final m in re.allMatches(text)) {
      if (m.end == m.start) continue;
      final line = _lineOf(lineStarts, m.start);
      final start = lineStarts[line];
      final end = line + 1 < lineStarts.length
          ? lineStarts[line + 1] - 1
          : text.length;
      final lineText = text.substring(start, end);
      out.add(
        SearchMatch(
          path: path,
          line: line,
          column: m.start - start,
          length: (m.end > end ? end : m.end) - m.start,
          lineText: lineText.length > 400
              ? lineText.substring(0, 400)
              : lineText,
        ),
      );
      if (out.length >= maxMatches) return false;
    }
    return true;
  }

  static int _lineOf(List<int> starts, int offset) {
    var lo = 0, hi = starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// [text] with every match of [query] replaced. A regex replacement may
  /// use `$1`… for groups. Returns the new text and the replacement count.
  static (String, int) replace(String text, SearchQuery query, String with_) {
    final re = query.toRegExp();
    var count = 0;
    final result = text.replaceAllMapped(re, (m) {
      if (m.end == m.start) return m[0]!;
      count++;
      if (!query.regex) return with_;
      return with_.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
        final index = int.parse(g[1]!);
        return index <= m.groupCount ? (m[index] ?? '') : g[0]!;
      });
    });
    return (result, count);
  }
}
