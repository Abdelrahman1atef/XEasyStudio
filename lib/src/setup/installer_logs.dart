import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
// (1603, 5002) does not say why an installer stopped; the lines kept here go
// into the row's log and the error report, so a failure can be fixed without
// asking the user for files.

/// How a tool's installer writes its log.
enum InstallerLog {
  /// Windows Installer (`msiexec /l*v <file>`): UTF-16 text with
  /// `Error 1310. â€¦` lines.
  msi,

  /// WiX Burn bundles (Swift, Python): `/log <file>`.
  burn,

  /// Inno Setup (Git for Windows): `/LOG=<file>`.
  inno,

  /// The Visual Studio bootstrapper takes no log argument; it writes
  /// `dd_*.log` files to %TEMP%.
  visualStudio;

  /// The log kind of a lock `method` (`msi`, `exe`, `inno`,
  /// `vsBootstrapper`), or null for tools without an installer log.
  static InstallerLog? ofMethod(String? method) => switch (method) {
    'msi' => msi,
    // Every `exe` in the lock (Swift, Python) is a WiX Burn bundle.
    'exe' => burn,
    'inno' => inno,
    'vsBootstrapper' => visualStudio,
    _ => null,
  };

  /// The arguments that make the installer write its log to [file]; empty
  /// for the Visual Studio bootstrapper.
  List<String> arguments(String file) => switch (this) {
    msi => ['/l*v', file],
    burn => ['/log', file],
    inno => ['/LOG=$file'],
    visualStudio => const [],
  };

  /// Who the [headline] quotes in the row's message.
  String get speaker => this == msi ? 'Windows Installer' : 'Its log';

  RegExp get _pattern => switch (this) {
    msi => RegExp(
      r'\bError \d{4}\.|-- Error \d+|-- Installation failed|'
      r'returned actual error code|Return value 3\.',
    ),
    burn => RegExp(r'\b[Ee]rror 0x[0-9a-fA-F]{8}'),
    inno => RegExp(r'\b(fatal|exception|error|failed)\b', caseSensitive: false),
    visualStudio => RegExp(
      r'\b(error|exception|failed|failure)\b',
      caseSensitive: false,
    ),
  };
}

/// The `MSI (s) (A4:B8) [12:34:56:789]: ` start of a Windows Installer line.
final _msiPrefix = RegExp(
  r'^MSI \([sc]\) \([0-9A-Fa-f]+[:!][0-9A-Fa-f]+\) \[[\d:]+\]: ',
);

/// The longest line kept from a log.
const _maxLine = 300;

/// The text of a log file: UTF-16 (msiexec writes it with a BOM) or UTF-8.
/// Never throws.
String decodeLog(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _utf16(bytes, 2, little: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _utf16(bytes, 2, little: false);
  }
  // UTF-16 LE without a BOM: plain text has a zero after every letter.
  if (bytes.length >= 4 && bytes[0] != 0 && bytes[1] == 0 && bytes[3] == 0) {
    return _utf16(bytes, 0, little: true);
  }
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  return utf8.decode(bom ? bytes.sublist(3) : bytes, allowMalformed: true);
}

String _utf16(List<int> bytes, int start, {required bool little}) {
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    units.add(
      little ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1],
    );
  }
  return String.fromCharCodes(units);
}

/// The lines of [text] that say why the installer stopped, each once and at
/// most [max]: the first ones (the cause comes first; later ones are the
/// rollback), except for Visual Studio, whose last ones are the cause.
List<String> logErrors(InstallerLog kind, String text, {int max = 10}) {
  final pattern = kind._pattern;
  final hits = <String>[];
  final seen = <String>{};
  for (final raw in const LineSplitter().convert(text)) {
    var line = raw.trim();
    if (line.isEmpty || !pattern.hasMatch(line)) continue;
    line = line.replaceFirst(_msiPrefix, '');
    if (line.length > _maxLine) line = '${line.substring(0, _maxLine)}â€¦';
    if (seen.add(line)) hits.add(line);
  }
  if (hits.length <= max) return hits;
  return kind == InstallerLog.visualStudio
      ? hits.sublist(hits.length - max)
      : hits.sublist(0, max);
}

/// The one line that best says why, for the row's message: Windows
/// Installer's own words (`Error 1310. Error writing to file: â€¦`) when it
/// gave them. Null when the log said nothing.
String? logHeadline(InstallerLog kind, List<String> errors) {
  if (errors.isEmpty) return null;
  switch (kind) {
    case InstallerLog.msi:
      for (final line in errors) {
        final words = RegExp(r'Error \d{4}\..*').firstMatch(line);
        if (words != null) return words.group(0)!.trim();
      }
      return errors.first;
    case InstallerLog.visualStudio:
      // Lines come per file (see [visualStudioLogErrors]), the best file
      // first: an `_errors` log's first line, else that file's last error.
      final file = errors.first.split(': ').first;
      final same = [
        for (final line in errors)
          if (line.startsWith('$file: ')) line,
      ];
      if (same.isEmpty) return errors.last;
      return file.toLowerCase().contains('_errors') ? same.first : same.last;
    case InstallerLog.burn:
    case InstallerLog.inno:
      return errors.first;
  }
}

/// The Visual Studio installer's error lines from the `dd_*.log` files it
/// wrote to [tempDirectory] since [since]: the `_errors` logs first (they
/// hold only errors), then the newest others. Each line starts with its
/// file's name. Never throws.
Future<List<String>> visualStudioLogErrors(
  String tempDirectory,
  DateTime since, {
  int max = 12,
}) async {
  final logs = <(File, DateTime)>[];
  try {
    final dir = Directory(tempDirectory);
    if (!dir.existsSync()) return const [];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path).toLowerCase();
      if (!name.startsWith('dd_') || !name.endsWith('.log')) continue;
      final modified = entity.lastModifiedSync();
      if (modified.isBefore(since)) continue;
      logs.add((entity, modified));
    }
  } on FileSystemException {
    return const [];
  }
  bool errorsOnly(File file) =>
      p.basename(file.path).toLowerCase().contains('_errors');
  logs.sort((a, b) {
    final first = (errorsOnly(a.$1) ? 0 : 1).compareTo(
      errorsOnly(b.$1) ? 0 : 1,
    );
    return first != 0 ? first : b.$2.compareTo(a.$2);
  });
  final lines = <String>[];
  for (final (file, _) in logs.take(4)) {
    String text;
    try {
      text = decodeLog(await file.readAsBytes());
    } on FileSystemException {
      continue;
    }
    final found = errorsOnly(file)
        ? [
            for (final line in const LineSplitter().convert(text))
              if (line.trim().isNotEmpty) line.trim(),
          ].take(6)
        : logErrors(InstallerLog.visualStudio, text, max: 6);
    final name = p.basename(file.path);
    for (final line in found) {
      final short = line.length > _maxLine
          ? '${line.substring(0, _maxLine)}â€¦'
          : line;
      lines.add('$name: $short');
    }
    if (lines.length >= max) break;
  }
  return lines.take(max).toList();
}
