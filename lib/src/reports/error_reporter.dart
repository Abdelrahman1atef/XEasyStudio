import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../licence/account_api.dart';
import '../state/job.dart';
import '../state/settings.dart';
import 'error_report.dart';

/// How a send ended.
enum SendResult {
  /// The service has it.
  sent,

  /// The service refused it for good (too large, malformed): never retried.
  refused,

  /// No answer (offline, a server error, too many reports): kept and retried
  /// at the next start.
  failed,
}

/// Posts reports to the `report` function, with the user's session when they
/// are signed in (the server takes the email from it, never from the body).
class ReportSender {
  ReportSender({
    required this.baseUrl,
    required this.publishableKey,
    AuthHttp? http,
    this.accessToken,
  }) : _http = http ?? ioAuthHttp;

  final Uri baseUrl;
  final String publishableKey;
  final AuthHttp _http;

  /// The signed-in user's access token, or null.
  final Future<String?> Function()? accessToken;

  Future<SendResult> send(ErrorReport report) async {
    String? token;
    try {
      token = await accessToken?.call();
    } on Object {
      token = null;
    }
    final body = report.toJson();
    assert(ErrorReport.fields.containsAll(body.keys));
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    try {
      final reply = await _http(
        baseUrl.replace(path: '$base/functions/v1/report'),
        body,
        {
          'apikey': publishableKey,
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
      );
      if (reply.status == 200 || reply.status == 201) return SendResult.sent;
      if (reply.status == 400 || reply.status == 413) return SendResult.refused;
      return SendResult.failed;
    } on Object {
      return SendResult.failed;
    }
  }
}

/// Catches app errors and failed builds, asks the user (or follows their
/// "Always send" / "Never send"), and sends the reports.
///
/// Without a [sender] (developer builds, tests) it is off: nothing is asked
/// and nothing is sent.
class ErrorReporter extends ChangeNotifier {
  ErrorReporter({
    required this.settings,
    this.sender,
    ReportScrubber? scrubber,
    this.appVersion,
    this.os,
    this.outbox,
  }) : scrubber = scrubber ?? ReportScrubber();

  final Settings settings;
  final ReportSender? sender;
  final ReportScrubber scrubber;
  final String? appVersion;
  final String? os;

  /// Reports that could not be sent, retried at the next start.
  final File? outbox;

  /// The engine version and the open project, set by the app once known.
  String? Function()? engineVersion;
  String? Function()? projectPath;

  bool get enabled => sender != null;

  /// The most reports waiting for an answer at once; more are dropped.
  static const maxWaiting = 3;

  /// The most reports kept in the outbox.
  static const maxOutbox = 20;

  final List<ErrorReport> _waiting = [];
  final Set<String> _seen = {};
  bool _building = false;

  /// The report the "Send a report?" window shows now, if any.
  ErrorReport? get pending => _waiting.isEmpty ? null : _waiting.first;

  /// A short line for the user after a report went without asking, read once
  /// with [takeNotice].
  String? _notice;
  String? get notice => _notice;
  String? takeNotice() {
    final n = _notice;
    _notice = null;
    return n;
  }

  /// An error inside the app, from the Flutter and platform hooks.
  void reportError(
    Object error,
    StackTrace? stack, {
    required String source,
    String? context,
  }) {
    if (!enabled || _building) return;
    _building = true; // an error while building the report is not reported
    try {
      _offer(
        ErrorReport.fromError(
          error,
          stack,
          scrubber: scrubber,
          source: source,
          context: context,
          appVersion: appVersion,
          engineVersion: _engine(),
          os: os,
        ),
      );
    } on Object {
      // Reporting must never add a second problem.
    } finally {
      _building = false;
    }
  }

  /// A listed job ended; a failed build or setup is offered.
  void jobFinished(Job job) {
    if (!enabled || job.status != JobStatus.failed || job.authorizationDenied) return;
    try {
      final report = ErrorReport.fromJob(
        job,
        scrubber: scrubber,
        plugins: nativePluginsOf(projectPath?.call()),
        appVersion: appVersion,
        engineVersion: _engine(),
        os: os,
      );
      if (report != null) _offer(report);
    } on Object {
      // as above
    }
  }

  /// A tool the setup page could not install (spec 045); offered like a
  /// failed setup job.
  void setupFailed({
    required String tool,
    required String step,
    required String message,
    List<String> log = const [],
  }) {
    if (!enabled) return;
    try {
      String clean(String s) {
        final one = scrubber.scrub(s);
        return one.length > ErrorReport.maxLineLength
            ? '${one.substring(0, ErrorReport.maxLineLength)}…'
            : one;
      }

      final lines = [
        for (final line in log.reversed.take(ErrorReport.maxLogLines))
          clean(line),
      ].reversed.toList();
      _offer(
        ErrorReport(
          kind: ReportKind.setup,
          signature: ErrorReport.signatureOf(['setup', tool, step]),
          title: 'Installing $tool failed at "$step"',
          message: clean(message),
          detail: {
            'command': 'setup page: install $tool',
            'failedStep': step,
            'issues': [clean(message)],
            'log': lines,
          },
          appVersion: appVersion,
          engineVersion: _engine(),
          os: os,
        ),
      );
    } on Object {
      // Reporting must never add a second problem.
    }
  }

  String? _engine() {
    try {
      return engineVersion?.call();
    } on Object {
      return null;
    }
  }

  void _offer(ErrorReport report) {
    // Each problem once per session: the same error again is not asked again.
    if (!_seen.add(report.signature)) return;
    switch (settings.reportMode) {
      case ReportMode.never:
        return;
      case ReportMode.always:
        unawaited(_deliver(report, quiet: true));
      case ReportMode.ask:
        if (_waiting.length >= maxWaiting) return;
        _waiting.add(report);
        notifyListeners();
    }
  }

  /// The user said Send (with their [note]). [always] stops asking from now on.
  Future<SendResult> send(
    ErrorReport report, {
    String? note,
    bool always = false,
  }) async {
    _waiting.remove(report);
    if (always) await settings.update((s) => s.reportMode = ReportMode.always);
    notifyListeners();
    return _deliver(report.withNote(note), quiet: false);
  }

  /// The user said Don't send.
  void dismiss(ErrorReport report) {
    _waiting.remove(report);
    notifyListeners();
  }

  Future<SendResult> _deliver(ErrorReport report, {required bool quiet}) async {
    final s = sender;
    if (s == null) return SendResult.failed;
    final result = await s.send(report);
    if (result == SendResult.failed) await _keep(report);
    if (quiet) {
      _notice = switch (report.kind) {
        ReportKind.crash => 'The app hit a problem. A report was sent.',
        ReportKind.build => 'The build failed. An error report was sent.',
        ReportKind.setup => 'Setup failed. An error report was sent.',
      };
      notifyListeners();
    }
    return result;
  }

  // ----- The outbox: reports the user agreed to send while offline ---------

  Future<void> _keep(ErrorReport report) async {
    final file = outbox;
    if (file == null) return;
    try {
      final kept = await _readOutbox(file);
      kept.add(report.toJson());
      final last = kept.length > maxOutbox
          ? kept.sublist(kept.length - maxOutbox)
          : kept;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(last));
    } on Object {
      // A full or read-only disk: the report is lost, nothing else breaks.
    }
  }

  static Future<List<Object?>> _readOutbox(File file) async {
    try {
      if (!await file.exists()) return [];
      final json = jsonDecode(await file.readAsString());
      return json is List ? List<Object?>.of(json) : [];
    } on Object {
      return [];
    }
  }

  /// Sends what the outbox holds (at start, in the background). Reports that
  /// still cannot be sent stay for the next start.
  Future<void> flushOutbox() async {
    final file = outbox;
    final s = sender;
    if (file == null || s == null) return;
    final kept = await _readOutbox(file);
    if (kept.isEmpty) return;
    final left = <Object?>[];
    for (final json in kept) {
      final report = ErrorReport.fromJson(json);
      if (report == null) continue;
      if (await s.send(report) == SendResult.failed) left.add(json);
    }
    try {
      if (left.isEmpty) {
        await file.delete();
      } else {
        await file.writeAsString(jsonEncode(left));
      }
    } on Object {
      // as above
    }
  }
}
