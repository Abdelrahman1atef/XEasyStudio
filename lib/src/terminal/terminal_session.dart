import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:path/path.dart' as p;
import 'package:xterm/xterm.dart';

import '../host/host_platform.dart';
import 'shell_integration.dart';

/// A process in a pseudo-terminal. [NativePty] in the app, faked in tests.
abstract class PtyProcess {
  Stream<Uint8List> get output;
  Future<int> get exitCode;
  void write(Uint8List data);
  void resize(int rows, int columns);
  void kill();
}

typedef PtyStarter = PtyProcess Function(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
  required int rows,
  required int columns,
});

/// [PtyProcess] over flutter_pty (ConPTY on Windows).
class NativePty implements PtyProcess {
  NativePty(this._pty);

  static PtyProcess start(
    String executable,
    List<String> arguments, {
    required String workingDirectory,
    required Map<String, String> environment,
    required int rows,
    required int columns,
  }) => NativePty(
    Pty.start(
      executable,
      arguments: arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      rows: rows,
      columns: columns,
    ),
  );

  final Pty _pty;

  @override
  Stream<Uint8List> get output => _pty.output;
  @override
  Future<int> get exitCode => _pty.exitCode;
  @override
  void write(Uint8List data) => _pty.write(data);
  @override
  void resize(int rows, int columns) => _pty.resize(rows, columns);
  @override
  void kill() => _pty.kill();
}

/// A shell the terminal can open (spec 044 §3.4).
class ShellProfile {
  const ShellProfile(
    this.id,
    this.name,
    this.executable, [
    this.arguments = const [],
  ]);
  final String id;
  final String name;
  final String executable;
  final List<String> arguments;
}

/// The shells on this PC: PowerShell (default), PowerShell 7, Command
/// Prompt and Git Bash, as found.
List<ShellProfile> detectShells({
  required Map<String, String> environment,
  String? gitBash,
  bool Function(String path)? exists,
}) {
  // The Microsoft Store's PowerShell 7 is an app execution alias: a link
  // that File.existsSync reports as missing, but CreateProcess starts.
  final has =
      exists ??
      ((path) =>
          File(path).existsSync() ||
          FileSystemEntity.typeSync(path, followLinks: false) ==
              FileSystemEntityType.link);
  String? env(String name) => environment.entries
      .where((e) => e.key.toLowerCase() == name.toLowerCase())
      .map((e) => e.value)
      .firstOrNull;
  if (!Platform.isWindows) {
    final shell = env('SHELL') ?? '/bin/bash';
    return [
      ShellProfile('shell', p.basename(shell), shell, const ['-l']),
    ];
  }
  final systemRoot = env('SystemRoot') ?? r'C:\Windows';
  final profiles = <ShellProfile>[];
  final powershell = p.join(
    systemRoot,
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  );
  profiles.add(
    ShellProfile(
      'powershell',
      'PowerShell',
      has(powershell) ? powershell : 'powershell.exe',
      const ['-NoLogo'],
    ),
  );
  for (final dir in (env('PATH') ?? '').split(';')) {
    if (dir.isEmpty) continue;
    final pwsh = p.join(dir, 'pwsh.exe');
    if (has(pwsh)) {
      profiles.add(
        ShellProfile('pwsh', 'PowerShell 7', pwsh, const ['-NoLogo']),
      );
      break;
    }
  }
  final cmd = env('ComSpec') ?? p.join(systemRoot, 'System32', 'cmd.exe');
  profiles.add(ShellProfile('cmd', 'Command Prompt', cmd));
  if (gitBash != null) {
    profiles.add(
      ShellProfile('gitbash', 'Git Bash', gitBash, const ['--login', '-i']),
    );
  }
  return profiles;
}

/// Where the last command typed in a shell is (from the shell's OSC 133
/// marks; shells without Studio's setup never leave [none]).
enum CommandPhase { none, running, succeeded, failed }

class CommandStatus {
  const CommandStatus(
    this.phase, {
    this.exitCode,
    this.duration,
    this.startedAt,
  });

  static const none = CommandStatus(CommandPhase.none);

  final CommandPhase phase;
  final int? exitCode;
  final Duration? duration;

  /// When the running command started (for a live timer).
  final DateTime? startedAt;
}

/// One terminal tab: an xterm screen connected to a shell in a PTY.
class TerminalSession extends ChangeNotifier {
  TerminalSession({
    required this.profile,
    required this.workingDirectory,
    required this.environment,
    PtyStarter? starter,
    this.title = '',
    this.launch,
    this.onCommandFinished,
    DateTime Function()? clock,
  }) : _starter = starter ?? NativePty.start,
       _clock = clock ?? DateTime.now,
       terminal = Terminal(maxLines: 10000);

  final ShellProfile profile;
  final String workingDirectory;
  final Map<String, String> environment;
  final PtyStarter _starter;
  final Terminal terminal;

  /// How the shell is started when Studio's shell setup applies; otherwise
  /// the [profile]'s program as it is.
  final ShellLaunch? launch;

  /// Called when a command ends (from the shell's marks).
  final void Function(TerminalSession session, CommandStatus status)?
  onCommandFinished;
  final DateTime Function() _clock;

  /// The last command's state, from the shell's OSC 133 marks.
  final ValueNotifier<CommandStatus> command = ValueNotifier(
    CommandStatus.none,
  );

  /// Handles `OSC 133 ; C` (a command starts) and `OSC 133 ; D ; code`
  /// (it ended). Other marks (prompt start/end) need nothing.
  void _shellMark(List<String> args) {
    if (_disposed || args.isEmpty) return;
    switch (args.first) {
      case 'C':
        command.value = CommandStatus(
          CommandPhase.running,
          startedAt: _clock(),
        );
      case 'D':
        final started = command.value.startedAt;
        if (command.value.phase != CommandPhase.running || started == null) {
          return;
        }
        final code = args.length > 1 ? int.tryParse(args[1]) ?? 1 : 0;
        final status = CommandStatus(
          code == 0 ? CommandPhase.succeeded : CommandPhase.failed,
          exitCode: code,
          duration: _clock().difference(started),
        );
        command.value = status;
        onCommandFinished?.call(this, status);
    }
  }

  /// Selection and link highlights; kept per tab so they survive switching.
  final TerminalController controller = TerminalController();
  String title;

  PtyProcess? _pty;
  StreamSubscription<String>? _output;
  int? exitCode;

  /// How long after the last output the tab still counts as [busy].
  static const busyFor = Duration(milliseconds: 700);

  /// `true` while output arrived in the last [busyFor].
  final ValueNotifier<bool> busy = ValueNotifier(false);

  /// Bumped on every output chunk (the view rescans links after it).
  final ValueNotifier<int> outputTick = ValueNotifier(0);
  Timer? _busyTimer;

  void _onOutput(String data) {
    terminal.write(data);
    if (_disposed) return;
    busy.value = true;
    outputTick.value++;
    _busyTimer?.cancel();
    _busyTimer = Timer(busyFor, () {
      if (!_disposed) busy.value = false;
    });
  }

  /// Why the shell could not start.
  String? problem;

  bool get running => _pty != null && exitCode == null;

  void start() {
    if (_pty != null) return;
    try {
      final pty = _starter(
        launch?.executable ?? profile.executable,
        launch?.arguments ?? profile.arguments,
        workingDirectory: workingDirectory,
        environment: {...environment, ...?launch?.environment},
        rows: terminal.viewHeight,
        columns: terminal.viewWidth,
      );
      _pty = pty;
      _output = pty.output
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_onOutput);
      terminal.onOutput = (data) =>
          pty.write(Uint8List.fromList(utf8.encode(data)));
      terminal.onResize = (width, height, pixelWidth, pixelHeight) {
        if (width > 0 && height > 0) pty.resize(height, width);
      };
      terminal.onTitleChange = (text) {
        // Shells set the title to their own exe path at start: keep ours.
        if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(text.trim())) return;
        title = text;
        notifyListeners();
      };
      terminal.onPrivateOSC = (code, args) {
        if (code == '133') _shellMark(args);
      };
      unawaited(
        pty.exitCode.then((code) {
          exitCode = code;
          terminal.write('\r\n[Process ended with exit code $code]\r\n');
          notifyListeners();
        }),
      );
    } on Object catch (e) {
      problem = 'The shell did not start: $e';
      terminal.write('$problem\r\n');
    }
    notifyListeners();
  }

  /// Types [text] into the shell (from a "Run in terminal" action).
  void send(String text) => _pty?.write(Uint8List.fromList(utf8.encode(text)));

  bool _disposed = false;

  @override
  void notifyListeners() {
    // The shell's exit arrives after the tab was closed.
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _busyTimer?.cancel();
    _output?.cancel();
    if (running) _pty?.kill();
    busy.dispose();
    outputTick.dispose();
    command.dispose();
    controller.dispose();
    super.dispose();
  }
}

/// The terminal tabs of one project.
class TerminalManager extends ChangeNotifier {
  TerminalManager({
    required this.workingDirectory,
    required this.environment,
    required this.profiles,
    this.defaultProfileId = 'powershell',
    this._starter,
    this.prepare,
    this.longCommand = const Duration(seconds: 30),
    Future<bool> Function()? alert,
    this.clock,
  }) : _alert = alert ?? WindowsHost.flashTaskbar;

  /// The time source for command durations (tests).
  final DateTime Function()? clock;

  final String workingDirectory;
  final Map<String, String> Function() environment;
  final List<ShellProfile> Function() profiles;
  String defaultProfileId;
  final PtyStarter? _starter;

  /// Studio's shell setup for a profile (`null`: start it plain). Read when
  /// a tab opens, so a Settings change applies to the next terminal.
  final ShellLaunch? Function(ShellProfile profile)? prepare;

  /// Commands at least this long call [_alert] when they end (the taskbar
  /// flashes if Studio is in the background).
  final Duration longCommand;
  final Future<bool> Function() _alert;

  void _finished(TerminalSession session, CommandStatus status) {
    if ((status.duration ?? Duration.zero) >= longCommand) {
      unawaited(_alert());
    }
  }

  final List<TerminalSession> sessions = [];
  TerminalSession? active;
  int _counter = 0;

  TerminalSession open({String? profileId, String? directory}) {
    final all = profiles();
    final profile =
        all.where((s) => s.id == (profileId ?? defaultProfileId)).firstOrNull ??
        all.first;
    _counter++;
    final session = TerminalSession(
      profile: profile,
      workingDirectory: directory ?? workingDirectory,
      environment: environment(),
      starter: _starter,
      title: _counter == 1 ? 'Local' : 'Local ($_counter)',
      launch: prepare?.call(profile),
      onCommandFinished: _finished,
      clock: clock,
    );
    session.addListener(notifyListeners);
    sessions.add(session);
    active = session;
    session.start();
    notifyListeners();
    return session;
  }

  void select(TerminalSession session) {
    active = session;
    notifyListeners();
  }

  void close(TerminalSession session) {
    sessions.remove(session);
    session.removeListener(notifyListeners);
    session.dispose();
    if (active == session) active = sessions.lastOrNull;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final session in sessions) {
      session.removeListener(notifyListeners);
      session.dispose();
    }
    sessions.clear();
    super.dispose();
  }
}
