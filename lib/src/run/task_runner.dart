import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../cli/secret_redactor.dart';
import '../workbench/tool_launcher.dart';

enum TaskStatus { running, succeeded, failed, cancelled }

class TaskLine {
  const TaskLine(this.text, {this.error = false});
  final String text;
  final bool error;
}

/// One run of a task, tool or test command: its output and outcome. Shown
/// as a tab in the Run tool window next to the xcross jobs.
class TaskRun extends ChangeNotifier {
  TaskRun({
    required this.title,
    required this.commandLine,
    this.maxLines = 8000,
    Iterable<String> secrets = const [],
  }) : started = DateTime.now(),
       _redactor = SecretRedactor(secrets);

  final String title;
  final String commandLine;
  final int maxLines;
  final DateTime started;
  final SecretRedactor _redactor;

  final List<TaskLine> lines = [];
  TaskStatus status = TaskStatus.running;
  int? exitCode;
  DateTime? finished;
  ToolProcess? _process;
  bool _cancelled = false;

  /// Raw stdout lines (redacted) for parsers such as the test runner.
  final _stdoutLines = StreamController<String>.broadcast(sync: true);
  Stream<String> get stdoutLines => _stdoutLines.stream;

  final _done = Completer<TaskStatus>();
  Future<TaskStatus> get done => _done.future;

  bool get isRunning => status == TaskStatus.running;
  Duration get elapsed => (finished ?? DateTime.now()).difference(started);

  void add(String text, {bool error = false}) {
    lines.add(TaskLine(_redactor.redact(text), error: error));
    if (lines.length > maxLines) lines.removeRange(0, lines.length - maxLines);
    notifyListeners();
  }

  Future<void> _attach(ToolProcess process, {bool echoStdout = true}) async {
    _process = process;
    if (_cancelled) unawaited(process.kill());
    final out = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          final redacted = _redactor.redact(line);
          _stdoutLines.add(redacted);
          if (echoStdout) add(redacted);
        })
        .asFuture<void>();
    final err = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) => add(line, error: true))
        .asFuture<void>();
    final code = await process.exitCode;
    await Future.wait([out, err])
        .timeout(const Duration(seconds: 3), onTimeout: () => const []);
    _finish(code);
  }

  void _finish(int code) {
    exitCode = code;
    finished = DateTime.now();
    status = _cancelled
        ? TaskStatus.cancelled
        : (code == 0 ? TaskStatus.succeeded : TaskStatus.failed);
    add(
      _cancelled ? 'Stopped.' : 'Process finished with exit code $code',
      error: !_cancelled && code != 0,
    );
    unawaited(_stdoutLines.close());
    if (!_done.isCompleted) _done.complete(status);
  }

  void _failToStart(Object error) {
    add('Could not start: $error', error: true);
    exitCode = -1;
    finished = DateTime.now();
    status = TaskStatus.failed;
    unawaited(_stdoutLines.close());
    if (!_done.isCompleted) _done.complete(status);
    notifyListeners();
  }

  Future<void> cancel() async {
    if (!isRunning) return;
    _cancelled = true;
    await _process?.kill();
  }

  /// Writes [text] to the process's stdin (r / R for flutter run).
  void send(String text) => _process?.write(utf8.encode(text));
}

/// Starts tasks and keeps their runs for the Run tool window.
class TaskCenter extends ChangeNotifier {
  TaskCenter(this.launcher);

  final ToolLauncher launcher;
  final List<TaskRun> runs = [];

  static const maxRuns = 30;

  TaskRun start({
    required String title,
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    Map<String, String> environment = const {},
    Iterable<String> secrets = const [],
    bool echoStdout = true,
  }) {
    final run = TaskRun(
      title: title,
      commandLine: [executable, ...arguments].join(' '),
      secrets: secrets,
    );
    run.add('> ${run.commandLine}');
    run.addListener(notifyListeners);
    runs.add(run);
    while (runs.length > maxRuns) {
      final old = runs.firstWhere(
        (r) => !r.isRunning,
        orElse: () => runs.first,
      );
      if (old.isRunning) break;
      runs.remove(old);
      old.removeListener(notifyListeners);
    }
    notifyListeners();
    unawaited(() async {
      try {
        final process = await launcher.start(
          executable,
          arguments,
          workingDirectory: workingDirectory,
          environment: environment,
        );
        await run._attach(process, echoStdout: echoStdout);
      } on Object catch (e) {
        run._failToStart(e);
      }
    }());
    return run;
  }

  void remove(TaskRun run) {
    if (run.isRunning) return;
    runs.remove(run);
    run.removeListener(notifyListeners);
    notifyListeners();
  }

  Future<void> stopAll() async {
    for (final run in runs.where((r) => r.isRunning).toList()) {
      await run.cancel();
    }
  }
}
