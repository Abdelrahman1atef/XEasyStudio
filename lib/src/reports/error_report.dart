import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cli/output_line.dart';
import '../cli/secret_redactor.dart';
import '../engine/sha256.dart';
import '../state/job.dart';

// Error reports (owner request 2026-11-11). A report is built on this PC,
// masked here (keys, passwords, emails, the user's folder and PC name), shown
// to the user in full, and sent only after their yes or their "Always send".
// It never carries source code, project files, Apple credentials or the
// licence key.

/// What failed: the app itself, a build, or a toolchain setup.
enum ReportKind { crash, build, setup }

/// Which failed jobs are reported, by the command they ran; null for the rest
/// (status reads, device lists, checks: their failures are part of normal use).
ReportKind? reportKindOf(List<String> command) {
  String at(int i) => i < command.length ? command[i] : '';
  final first = at(0);
  final second = at(1);
  return switch (first) {
    'flutter' ||
    'compose' when second == 'build' || second == 'run' => ReportKind.build,
    'flutter' when second == 'sdk' && at(2) != 'list' => ReportKind.setup,
    'publish' || 'install' || 'sign' => ReportKind.build,
    'ios' when second == 'prepare' => ReportKind.build,
    'setup' => ReportKind.setup,
    'sdk' when second == 'install' => ReportKind.setup,
    _ => null,
  };
}

/// Masks what could identify the user or unlock anything.
class ReportScrubber {
  /// [pcName] is masked too (names shorter than 3 characters are not).
  ReportScrubber({String? pcName})
    : _pc = pcName != null && pcName.trim().length >= 3 ? pcName.trim() : null;

  /// The masks for this PC (its name comes from the OS).
  factory ReportScrubber.forThisPc() {
    String? pc;
    try {
      pc = Platform.localHostname;
    } on Object {
      pc = null;
    }
    return ReportScrubber(pcName: pc);
  }

  final String? _pc;

  // C:\Users\<name>\…, /home/<name>/…, /Users/<name>/… (also JSON-escaped).
  static final _userFolder = RegExp(
    r'((?:[A-Za-z]:)?(?:\\\\|\\|/)(?:Users|home|Documents and Settings)(?:\\\\|\\|/))([^\\/:*?"<>|\r\n]+)',
    caseSensitive: false,
  );
  static final _email = RegExp(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+');
  static final _uuid = RegExp(
    r'\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b',
  );
  // iPhone UDIDs: 00008020-001A2B3C4D5E6F70 and the older 40 hex characters.
  static final _udid = RegExp(
    r'\b(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9a-fA-F]{40})\b',
  );
  // Bearer tokens and JWTs.
  static final _jwt = RegExp(
    r'\beyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,}\b|\b(bearer)\s+[\w.~+/=-]{16,}',
    caseSensitive: false,
  );

  /// [text] with secrets, emails, the user folder name, the PC name and
  /// device or account identifiers masked.
  String scrub(String text) {
    // Bearer tokens first: the labelled rule below would only mask the word
    // "Bearer". Then the licence key, the session tokens and every
    // `--password=` style value.
    var out = text.replaceAllMapped(
      _jwt,
      (m) => m[1] != null ? '${m[1]} <token>' : '<token>',
    );
    out = SecretRedactor(const <String>[]).redact(out);
    out = out.replaceAllMapped(_userFolder, (m) => '${m[1]}<user>');
    out = out.replaceAll(_email, '<email>');
    out = out.replaceAll(_uuid, '<id>');
    out = out.replaceAll(_udid, '<device>');
    final pc = _pc;
    if (pc != null) {
      out = out.replaceAll(
        RegExp(r'\b' + RegExp.escape(pc) + r'\b', caseSensitive: false),
        '<pc>',
      );
    }
    return out;
  }
}

/// One error report, as the user sees it before sending and as the server
/// stores it.
class ErrorReport {
  const ErrorReport({
    required this.kind,
    required this.signature,
    required this.title,
    this.message,
    this.detail = const {},
    this.note,
    this.appVersion,
    this.engineVersion,
    this.os,
  });

  final ReportKind kind;

  /// The same problem has the same signature on every PC, so the owner sees
  /// it counted once (a SHA-256 of what identifies it, never of user data).
  final String signature;
  final String title;
  final String? message;

  /// Command, failed step, issues, the last lines of output, native plugins;
  /// or for an app error its type and stack.
  final Map<String, Object?> detail;

  /// What the user typed (optional).
  final String? note;
  final String? appVersion;
  final String? engineVersion;
  final String? os;

  /// The keys the server accepts: nothing else is ever sent.
  static const fields = {
    'kind',
    'signature',
    'title',
    'message',
    'detail',
    'note',
    'app',
  };

  ErrorReport withNote(String? note) => ErrorReport(
    kind: kind,
    signature: signature,
    title: title,
    message: message,
    detail: detail,
    note: note == null || note.trim().isEmpty ? null : note.trim(),
    appVersion: appVersion,
    engineVersion: engineVersion,
    os: os,
  );

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'signature': signature,
    'title': title,
    if (message != null) 'message': message,
    'detail': detail,
    if (note != null) 'note': note,
    'app': {
      if (appVersion != null && appVersion!.isNotEmpty) 'version': appVersion,
      if (engineVersion != null) 'engine': engineVersion,
      if (os != null) 'os': os,
    },
  };

  /// Exactly what is sent, for "Show what is sent".
  String get preview => const JsonEncoder.withIndent('  ').convert(toJson());

  /// A saved report (the outbox), or null when it is not one.
  static ErrorReport? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = ReportKind.values.asNameMap()[json['kind']];
    final signature = json['signature'];
    final title = json['title'];
    if (kind == null || signature is! String || title is! String) return null;
    final app = json['app'] is Map ? json['app'] as Map : const {};
    String? text(Object? v) => v is String ? v : null;
    return ErrorReport(
      kind: kind,
      signature: signature,
      title: title,
      message: text(json['message']),
      detail: json['detail'] is Map
          ? Map<String, Object?>.from(json['detail'] as Map)
          : const {},
      note: text(json['note']),
      appVersion: text(app['version']),
      engineVersion: text(app['engine']),
      os: text(app['os']),
    );
  }

  /// The most output lines a report carries, the longest line, and the most
  /// characters of output in all (the server takes 64 KB of detail).
  static const maxLogLines = 250;
  static const maxLineLength = 300;
  static const maxLogChars = 36000;

  /// The report of a failed [job], or null when that kind of job is not
  /// reported, it did not fail, or Studio refused it (a plan limit is not an
  /// error).
  static ErrorReport? fromJob(
    Job job, {
    required ReportScrubber scrubber,
    List<String> plugins = const [],
    String? appVersion,
    String? engineVersion,
    String? os,
  }) {
    final kind = reportKindOf(job.command);
    if (kind == null || job.status != JobStatus.failed || job.refusal != null) {
      return null;
    }
    String clean(String s) {
      final one = scrubber.scrub(s);
      return one.length > maxLineLength
          ? '${one.substring(0, maxLineLength)}…'
          : one;
    }

    BuildStepView? failed;
    for (final step in job.steps.reversed) {
      if (step.status == 'failed') {
        failed = BuildStepView(step.name, step.message);
        break;
      }
    }
    final errors = [
      for (final line in job.lines)
        if (line.kind == LineKind.error) line,
    ];
    final issues = [for (final line in job.issues.take(30)) clean(line.text)];
    final firstError = errors.isEmpty ? null : errors.first;
    // An engine error can carry the tool's whole output after its first line,
    // and the cause is usually at the end ("error: Dependencies could not be
    // resolved …"). Cut to one length it was lost (2026-11-12), so the lines
    // are kept one by one and the cause is named in the message.
    final errorLines = firstError == null
        ? const <String>[]
        : _linesOf(firstError.text);
    final cause = errorLines.length > 1 ? _causeOf(errorLines) : null;
    final message = firstError != null
        ? [
            clean(errorLines.isEmpty ? firstError.text : errorLines.first),
            if (cause != null) clean(cause),
          ].join('\n')
        : failed?.message != null
        ? clean(failed!.message!)
        : 'The command ended with exit code ${job.exitCode ?? 'unknown'}.';
    final verb = job.command.take(2).join(' ');
    final title = failed == null
        ? '${job.title} failed'
        : '${job.title} failed at "${clean(failed.name)}"';
    // The last lines, newest kept first, within both limits.
    final log = <String>[];
    var chars = 0;
    var full = false;
    for (final line in job.lines.reversed) {
      for (final part in _linesOf(line.text).reversed) {
        final text = clean(part);
        if (log.length >= maxLogLines || chars + text.length > maxLogChars) {
          full = true;
          break;
        }
        chars += text.length + 1;
        log.add(text);
      }
      if (full) break;
    }
    return ErrorReport(
      kind: kind,
      signature: signatureOf([
        kind.name,
        verb,
        failed?.name ?? '',
        firstError?.code ?? _normalise(message.split('\n').first),
        // Two causes behind the same failed command are two problems.
        if (cause != null) _normalise(cause),
      ]),
      title: title.length > 200 ? title.substring(0, 200) : title,
      message: message,
      detail: {
        'command': clean(job.displayCommand),
        'exitCode': job.exitCode,
        if (failed != null) 'failedStep': clean(failed.name),
        'steps': [
          for (final step in job.steps)
            {
              'name': clean(step.name),
              'status': step.status,
              if (step.message != null) 'message': clean(step.message!),
            },
        ],
        'issues': issues,
        if (plugins.isNotEmpty) 'plugins': plugins,
        'log': log.reversed.toList(),
      },
      appVersion: appVersion,
      engineVersion: engineVersion,
      os: os,
    );
  }

  /// The report of an error inside the app. [source] is which hook caught it
  /// (`flutter`, `platform`); [context] what Flutter was doing.
  static ErrorReport fromError(
    Object error,
    StackTrace? stack, {
    required ReportScrubber scrubber,
    required String source,
    String? context,
    String? appVersion,
    String? engineVersion,
    String? os,
  }) {
    final type = error.runtimeType.toString();
    var text = scrubber.scrub(error.toString());
    if (text.length > 2000) text = '${text.substring(0, 2000)}…';
    final firstLine = text.split('\n').first.trim();
    final frames = (stack?.toString() ?? '')
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final shown = frames.take(60).map(scrubber.scrub).join('\n');
    // The signature: the type and the first frames of our own code, without
    // line numbers, so a new build with moved lines still groups together.
    final ours = frames.where((f) => f.contains('package:xeasy_studio/'));
    final key = (ours.isNotEmpty ? ours : frames)
        .take(4)
        .map(
          (f) => f
              .replaceAll(RegExp(r':\d+(:\d+)?\)?'), '')
              .replaceAll(RegExp(r'^#\d+\s+'), '')
              .trim(),
        );
    final title = firstLine.isEmpty ? type : firstLine;
    return ErrorReport(
      kind: ReportKind.crash,
      signature: signatureOf([
        'crash',
        type,
        ...key,
        if (key.isEmpty) _normalise(firstLine),
      ]),
      title: title.length > 200 ? '${title.substring(0, 199)}…' : title,
      message: text,
      detail: {
        'error': type,
        'source': source,
        if (context != null && context.isNotEmpty)
          'context': scrubber.scrub(context),
        if (shown.isNotEmpty) 'stack': shown,
      },
      appVersion: appVersion,
      engineVersion: engineVersion,
      os: os,
    );
  }

  /// SHA-256 (hex, first 32 characters) of [parts].
  static String signatureOf(List<String> parts) =>
      Sha256.hex(utf8.encode(parts.join('|'))).substring(0, 32);

  /// The non-empty lines of [text].
  static List<String> _linesOf(String text) => [
    for (final line in text.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trimRight(),
  ];

  /// The cause in an error's later lines: the first Dart compile error
  /// (`lib/main.dart:12:5: Error: …`, spec 045 report 2), else the last
  /// `error:` line after the first, or else the last line.
  static String _causeOf(List<String> lines) {
    for (final line in lines.skip(1)) {
      if (RegExp(r'\.dart:\d+:\d+: Error: ').hasMatch(line)) return line.trim();
    }
    for (final line in lines.skip(1).toList().reversed) {
      if (line.trimLeft().toLowerCase().startsWith('error:')) {
        return line.trim();
      }
    }
    return lines.last.trim();
  }

  // Digits, quoted values and paths differ between users for the same problem.
  static String _normalise(String text) {
    var s = text.toLowerCase();
    s = s.replaceAll(RegExp(r'''(["'`]).*?\1'''), '"…"');
    s = s.replaceAll(RegExp(r'\S*[\\/]\S*'), '<path>');
    s = s.replaceAll(RegExp(r'\d+'), '#');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length > 160 ? s.substring(0, 160) : s;
  }
}

/// The failed step of a build.
class BuildStepView {
  const BuildStepView(this.name, this.message);
  final String name;
  final String? message;
}

/// The iOS plugins of the Flutter project at [projectPath], as
/// `name-version` from Flutter's own `.flutter-plugins-dependencies` (the
/// plugins with native code, which are the usual cause of a failed build).
/// Empty when the file is missing or unreadable. Only names and versions:
/// never a path.
List<String> nativePluginsOf(String? projectPath) {
  if (projectPath == null || projectPath.isEmpty) return const [];
  try {
    final file = File(p.join(projectPath, '.flutter-plugins-dependencies'));
    if (!file.existsSync()) return const [];
    final json = jsonDecode(file.readAsStringSync());
    final ios = json is Map && json['plugins'] is Map
        ? (json['plugins'] as Map)['ios']
        : null;
    if (ios is! List) return const [];
    final out = <String>[];
    for (final plugin in ios.take(100)) {
      if (plugin is! Map || plugin['name'] is! String) continue;
      final name = plugin['name'] as String;
      final folder = plugin['path'] is String
          ? p.posix.basename(
              p.posix.normalize(
                (plugin['path'] as String).replaceAll(r'\', '/'),
              ),
            )
          : '';
      // A pub cache folder is `<name>-<version>`; anything else is a local
      // path, which may name the user's folders: only the name is kept.
      out.add(
        folder.startsWith('$name-') &&
                RegExp(r'^\d').hasMatch(folder.substring(name.length + 1))
            ? folder
            : name,
      );
    }
    return out;
  } on Object {
    return const [];
  }
}
