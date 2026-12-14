import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A child process started for the IDE (git, the Dart analysis server, tasks,
/// external tools). Unlike the xcross boundary ([ProcessLauncher]), it gives
/// raw stdin access (the language server needs framed bytes) and it may run
/// the user's own `.bat` tools (`flutter.bat`), as a terminal would.
abstract class ToolProcess {
  int get pid;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;

  /// Writes raw bytes to stdin.
  void write(List<int> bytes);

  /// Closes stdin (the child sees end of input).
  Future<void> closeStdin();

  /// Ends the process and the processes it started.
  Future<void> kill();
}

/// The result of a finished tool run.
class ToolResult {
  const ToolResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final String stdout;
  final String stderr;

  bool get ok => exitCode == 0;

  /// The useful error text: stderr, else stdout.
  String get message {
    final err = stderr.trim();
    return err.isNotEmpty ? err : stdout.trim();
  }
}

/// Starts IDE tool processes. Faked in tests.
abstract class ToolLauncher {
  Future<ToolProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String> environment = const {},
  });

  /// Runs to the end and collects the output as UTF-8 text.
  Future<ToolResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String> environment = const {},
    List<int>? stdin,
    Duration? timeout,
  }) async {
    final ToolProcess process;
    try {
      process = await start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
    } on Object catch (e) {
      return ToolResult(-1, '', '$e');
    }
    final out = <int>[];
    final err = <int>[];
    final outDone = process.stdout.listen(out.addAll).asFuture<void>();
    final errDone = process.stderr.listen(err.addAll).asFuture<void>();
    if (stdin != null) process.write(stdin);
    unawaited(process.closeStdin());
    var code = -1;
    try {
      final exit = process.exitCode;
      code = timeout == null ? await exit : await exit.timeout(timeout);
      await Future.wait([outDone, errDone])
          .timeout(const Duration(seconds: 5), onTimeout: () => const []);
    } on TimeoutException {
      await process.kill();
      return ToolResult(
        -1,
        utf8.decode(out, allowMalformed: true),
        'Timed out after ${timeout!.inSeconds} s.',
      );
    }
    return ToolResult(
      code,
      utf8.decode(out, allowMalformed: true),
      utf8.decode(err, allowMalformed: true),
    );
  }
}

/// [ToolLauncher] over `dart:io`.
class IoToolLauncher extends ToolLauncher {
  IoToolLauncher();

  /// `.bat` and `.cmd` files only run through cmd.exe.
  static bool needsShell(String executable) {
    final lower = executable.toLowerCase();
    return lower.endsWith('.bat') || lower.endsWith('.cmd');
  }

  @override
  Future<ToolProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String> environment = const {},
  }) async {
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment.isEmpty ? null : environment,
      runInShell: Platform.isWindows && needsShell(executable),
    );
    return _IoToolProcess(process);
  }
}

class _IoToolProcess implements ToolProcess {
  _IoToolProcess(this.process);

  final Process process;
  bool _stdinClosed = false;

  @override
  int get pid => process.pid;

  @override
  Stream<List<int>> get stdout => process.stdout;

  @override
  Stream<List<int>> get stderr => process.stderr;

  @override
  Future<int> get exitCode => process.exitCode;

  @override
  void write(List<int> bytes) {
    if (_stdinClosed) return;
    try {
      process.stdin.add(bytes);
    } on Object {
      _stdinClosed = true;
    }
  }

  @override
  Future<void> closeStdin() async {
    if (_stdinClosed) return;
    _stdinClosed = true;
    try {
      await process.stdin.close();
    } on Object {
      // The child already ended.
    }
  }

  @override
  Future<void> kill() async {
    if (Platform.isWindows) {
      try {
        await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
      } on ProcessException {
        // Fall through to the direct kill.
      }
    }
    process.kill();
  }
}
