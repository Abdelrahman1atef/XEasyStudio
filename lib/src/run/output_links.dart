import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A `file:line:col` reference in output text (spec 044 §3.3): Run,
/// Terminal, Tests and Problems turn these into links.
class OutputLink {
  const OutputLink({
    required this.start,
    required this.end,
    required this.target,
    this.line,
    this.column,
  });

  /// Where the link is in the text.
  final int start;
  final int end;

  /// The path, `package:` URI or `file:` URI as written.
  final String target;

  /// 1-based, as tools print them.
  final int? line;
  final int? column;
}

final _packageRef = RegExp(
  r'package:([A-Za-z0-9_]+)/([A-Za-z0-9_/\-.]+\.dart)(?:[:](\d+))?(?:[:](\d+))?',
);
final _pathRef = RegExp(
  r'(?:file:///)?((?:[A-Za-z]:)?[A-Za-z0-9_\-./\\]*[A-Za-z0-9_\-]\.'
  r'(?:dart|yaml|yml|json|arb|swift|m|mm|h|kt|kts|java|gradle|xml|plist|'
  r'c|cc|cpp|txt|md|sh|ps1|rb))'
  r'(?:(?::(\d+))(?::(\d+))?|\((\d+)(?:,(\d+))?\))?',
);

/// The links in [text].
List<OutputLink> findLinks(String text) {
  final links = <OutputLink>[];
  for (final m in _packageRef.allMatches(text)) {
    links.add(
      OutputLink(
        start: m.start,
        end: m.end,
        target: 'package:${m[1]}/${m[2]}',
        line: int.tryParse(m[3] ?? ''),
        column: int.tryParse(m[4] ?? ''),
      ),
    );
  }
  for (final m in _pathRef.allMatches(text)) {
    if (links.any((l) => m.start < l.end && m.end > l.start)) continue;
    // "package:x/y.dart" is handled above; skip its tail.
    if (m.start >= 8 &&
        text.substring(m.start - 8, m.start).endsWith('package:')) {
      continue;
    }
    final path = m[1]!;
    if (!path.contains('/') &&
        !path.contains('\\') &&
        m[2] == null &&
        m[4] == null) {
      // A bare "main.dart" without a line is too ambiguous.
      continue;
    }
    links.add(
      OutputLink(
        start: m.start,
        end: m.end,
        target: path,
        line: int.tryParse(m[2] ?? m[4] ?? ''),
        column: int.tryParse(m[3] ?? m[5] ?? ''),
      ),
    );
  }
  links.sort((a, b) => a.start.compareTo(b.start));
  return links;
}

final _webRef = RegExp(r'''https?://[^\s<>"'`]+''');

/// The `http(s)://` links in [text]; trailing punctuation is not part of
/// the link.
List<OutputLink> findWebLinks(String text) => [
  for (final m in _webRef.allMatches(text))
    if (_trimUrl(m[0]!) case final url when !url.endsWith('://'))
      OutputLink(start: m.start, end: m.start + url.length, target: url),
];

String _trimUrl(String url) {
  var end = url.length;
  while (end > 0) {
    final c = url[end - 1];
    if ('.,;:!?\''.contains(c)) {
      end--;
    } else if (c == ')' &&
        '('.allMatches(url.substring(0, end)).length <
            ')'.allMatches(url.substring(0, end)).length) {
      end--;
    } else if (c == ']' && !url.substring(0, end).contains('[')) {
      end--;
    } else {
      break;
    }
  }
  return url.substring(0, end);
}

/// Resolves link targets to files: project-relative paths, absolute paths,
/// `file:` URIs and `package:` URIs (through `.dart_tool/package_config.json`).
class LinkResolver {
  LinkResolver(this.root);

  final String root;
  Map<String, String>? _packages;

  Map<String, String> _packageRoots() {
    if (_packages != null) return _packages!;
    final result = <String, String>{};
    final config = File(p.join(root, '.dart_tool', 'package_config.json'));
    try {
      final json = jsonDecode(config.readAsStringSync());
      final packages = json is Map ? json['packages'] : null;
      if (packages is List) {
        for (final pkg in packages) {
          if (pkg is! Map ||
              pkg['name'] is! String ||
              pkg['rootUri'] is! String) {
            continue;
          }
          final rootUri = Uri.directory(
            p.join(root, '.dart_tool'),
            windows: Platform.isWindows,
          ).resolve(pkg['rootUri'] as String);
          final packageUri = pkg['packageUri'] is String
              ? pkg['packageUri'] as String
              : 'lib/';
          result[pkg['name'] as String] = rootUri
              .resolve(packageUri)
              .toFilePath(windows: Platform.isWindows);
        }
      }
    } on Object {
      // No package config yet (pub get not run): package links stay plain.
    }
    return _packages = result;
  }

  /// Forget cached package roots (after pub get).
  void reset() => _packages = null;

  /// The absolute file for [target], or `null` when it does not exist.
  String? resolve(String target) {
    String? path;
    if (target.startsWith('package:')) {
      final rest = target.substring(8);
      final slash = rest.indexOf('/');
      if (slash < 0) return null;
      final base = _packageRoots()[rest.substring(0, slash)];
      if (base == null) return null;
      path = p.join(base, rest.substring(slash + 1));
    } else if (target.startsWith('file:')) {
      path = Uri.parse(target).toFilePath(windows: Platform.isWindows);
    } else if (p.isAbsolute(target)) {
      path = target;
    } else {
      path = p.join(root, target);
    }
    path = p.normalize(path);
    return File(path).existsSync() ? path : null;
  }
}
