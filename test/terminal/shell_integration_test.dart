import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/product.dart';
import 'package:xeasy_studio/src/terminal/shell_integration.dart';
import 'package:xeasy_studio/src/terminal/terminal_session.dart';

class _FakePty implements PtyProcess {
  final out = StreamController<Uint8List>();
  String? executable;
  List<String>? arguments;
  Map<String, String>? environment;

  void say(String text) => out.add(Uint8List.fromList(utf8.encode(text)));

  @override
  Stream<Uint8List> get output => out.stream;
  @override
  Future<int> get exitCode => Completer<int>().future;
  @override
  void write(Uint8List data) {}
  @override
  void resize(int rows, int columns) {}
  @override
  void kill() {}
}

PtyStarter _starter(_FakePty pty) =>
    (
      executable,
      arguments, {
      required workingDirectory,
      required environment,
      required rows,
      required columns,
    }) {
      pty
        ..executable = executable
        ..arguments = arguments
        ..environment = environment;
      return pty;
    };

const _powershell = ShellProfile(
  'powershell',
  'PowerShell',
  r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
  ['-NoLogo'],
);

String _decode(String encoded) {
  final bytes = base64Decode(encoded);
  return String.fromCharCodes([
    for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8,
  ]);
}

/// Output with escape sequences made visible.
String _plain(Object? out) => '$out'.replaceAll('\x1b', r'\e');

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('xs-shell'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('launch', () {
    test('PowerShell gets its setup as an ASCII encoded command', () {
      final launch = integrateShell(_powershell, scriptDirectory: dir.path)!;
      expect(launch.executable, _powershell.executable);
      expect(launch.arguments.take(3), [
        '-NoLogo',
        '-NoExit',
        '-EncodedCommand',
      ]);
      final encoded = launch.arguments[3];
      expect(encoded.codeUnits.every((c) => c < 0x7F), isTrue);
      expect(_decode(encoded), powershellIntegration);
      expect(launch.environment['TERM_PROGRAM'], productName);
    });

    test('PowerShell 7 is recognised too', () {
      final launch = integrateShell(
        const ShellProfile('pwsh', 'PowerShell 7', r'C:\x\pwsh.exe'),
        scriptDirectory: dir.path,
      );
      expect(launch?.arguments, contains('-EncodedCommand'));
    });

    test('cmd runs a CRLF UTF-8 init script with the aliases', () {
      final launch = integrateShell(
        const ShellProfile('cmd', 'Command Prompt', r'C:\Windows\cmd.exe'),
        scriptDirectory: dir.path,
      )!;
      final init = p.join(dir.path, 'studio-cmd-init.cmd');
      expect(launch.arguments, ['/K', '"$init"']);
      final text = File(init).readAsStringSync();
      expect(text, contains('\r\n'));
      expect(text, startsWith('@chcp 65001'));
      expect(text, contains('╰─'));
      expect(
        File(p.join(dir.path, 'studio-cmd-macros.txt')).readAsStringSync(),
        contains(r'fpg=flutter pub get $*'),
      );
    });

    test('bash reads an LF rc file given by a quoted path', () {
      final launch = integrateShell(
        const ShellProfile('gitbash', 'Git Bash', r'C:\Git\bin\bash.exe'),
        scriptDirectory: dir.path,
      )!;
      final rc = p.join(dir.path, 'studio-bashrc.sh').replaceAll('\\', '/');
      expect(launch.arguments, ['--rcfile', '"$rc"', '-i']);
      expect(File(rc).readAsStringSync(), isNot(contains('\r')));
    });

    test('a non-ASCII script folder starts bash plain (flutter_pty limit)', () {
      final launch = integrateShell(
        const ShellProfile('gitbash', 'Git Bash', '/usr/bin/bash'),
        scriptDirectory: p.join(dir.path, 'مستخدم'),
      );
      expect(launch, isNull);
    });

    test('an unknown shell starts plain', () {
      expect(
        integrateShell(
          const ShellProfile('fish', 'fish', '/usr/bin/fish'),
          scriptDirectory: dir.path,
        ),
        isNull,
      );
    });

    test('the session starts the launch, not the bare profile', () async {
      final pty = _FakePty();
      final launch = integrateShell(_powershell, scriptDirectory: dir.path)!;
      TerminalSession(
        profile: _powershell,
        workingDirectory: '.',
        environment: const {'A': '1'},
        starter: _starter(pty),
        launch: launch,
      ).start();
      expect(pty.arguments, launch.arguments);
      expect(pty.environment, {'A': '1', 'TERM_PROGRAM': productName});
    });
  });

  group('command marks', () {
    testWidgets('C then D;0 is a success with its time', (tester) async {
      final pty = _FakePty();
      var now = DateTime(2026);
      final finished = <CommandStatus>[];
      final s = TerminalSession(
        profile: _powershell,
        workingDirectory: '.',
        environment: const {},
        starter: _starter(pty),
        clock: () => now,
        onCommandFinished: (_, status) => finished.add(status),
      )..start();
      pty.say('\x1b]133;A\x07prompt> \x1b]133;B\x07');
      await tester.pump();
      expect(s.command.value.phase, CommandPhase.none);
      pty.say('\x1b]133;C\x07');
      await tester.pump();
      expect(s.command.value.phase, CommandPhase.running);
      now = now.add(const Duration(milliseconds: 1234));
      pty.say('done\r\n\x1b]133;D;0\x07');
      await tester.pump();
      expect(s.command.value.phase, CommandPhase.succeeded);
      expect(s.command.value.duration, const Duration(milliseconds: 1234));
      expect(finished, hasLength(1));
      // The marks are not printed.
      expect(s.terminal.buffer.lines[0].toString(), startsWith('prompt> done'));
      await tester.pump(TerminalSession.busyFor);
      s.dispose();
    });

    testWidgets('a non-zero code is a failure; D without C is ignored', (
      tester,
    ) async {
      final pty = _FakePty();
      final s = TerminalSession(
        profile: _powershell,
        workingDirectory: '.',
        environment: const {},
        starter: _starter(pty),
      )..start();
      pty.say('\x1b]133;D;5\x07');
      await tester.pump();
      expect(s.command.value.phase, CommandPhase.none);
      pty.say('\x1b]133;C\x07\x1b]133;D;64\x07');
      await tester.pump();
      expect(s.command.value.phase, CommandPhase.failed);
      expect(s.command.value.exitCode, 64);
      await tester.pump(TerminalSession.busyFor);
      s.dispose();
    });

    testWidgets('only long commands raise the alert', (tester) async {
      final pty = _FakePty();
      var alerts = 0;
      var now = DateTime(2026);
      final m = TerminalManager(
        workingDirectory: '.',
        environment: () => const {},
        profiles: () => const [_powershell],
        alert: () async {
          alerts++;
          return true;
        },
        starter: _starter(pty),
        clock: () => now,
      );
      m.open();
      pty.say('\x1b]133;C\x07');
      await tester.pump();
      now = now.add(const Duration(seconds: 5));
      pty.say('\x1b]133;D;0\x07\x1b]133;C\x07');
      await tester.pump();
      expect(alerts, 0);
      now = now.add(const Duration(seconds: 31));
      pty.say('\x1b]133;D;1\x07');
      await tester.pump();
      expect(alerts, 1);
      await tester.pump(TerminalSession.busyFor);
      m.dispose();
    });
  });

  group('real shells on this PC', () {
    final windows = Platform.isWindows;

    Future<String> powershell(String exe) async {
      final result = await Process.run(exe, [
        '-NoProfile',
        '-NoLogo',
        '-NonInteractive',
        '-EncodedCommand',
        encodePowerShell(
          '$powershellIntegration\n'
          "prompt\n"
          "Write-Output '---'\n"
          "cmd /c exit 3; \$global:__xs.Start = [DateTime]::UtcNow; "
          "cmd /c exit 3; prompt\n"
          "Write-Output '---'\n"
          "Get-Command fpg, xc | ForEach-Object Name\n",
        ),
      ], stdoutEncoding: utf8);
      // Redirected PowerShell reports progress as CLIXML on stderr; only
      // error records count.
      expect('${result.stderr}', isNot(contains('S="Error"')));
      return '${result.stdout}';
    }

    test(
      'Windows PowerShell: prompt, marks, failed exit code, aliases',
      () async {
        final out = await powershell('powershell.exe');
        final parts = out.split('---');
        expect(_plain(parts[0]), contains(r'\e]133;A'));
        expect(parts[0], contains('╰─'));
        expect(parts[0], contains('❯'));
        expect(_plain(parts[1]), contains(r'\e]133;D;3'));
        expect(parts[1], contains('✗ exit 3'));
        expect(parts[2], contains('fpg'));
        expect(parts[2], contains('xc'));
      },
      skip: !windows,
    );

    // Found the way Studio finds it (a Store install is an alias link).
    final pwsh = windows
        ? detectShells(environment: Platform.environment)
              .where((s) => s.id == 'pwsh')
              .firstOrNull
              ?.executable
        : null;
    test('PowerShell 7: the same', () async {
      final out = await powershell(pwsh!);
      expect(_plain(out), contains(r'\e]133;D;3'));
      expect(out, contains('✗ exit 3'));
    }, skip: pwsh == null ? 'PowerShell 7 not on PATH' : false);

    const gitBash = r'C:\Program Files\Git\bin\bash.exe';
    test('Git Bash: prompt, marks and failed exit code', () async {
      integrateShell(
        const ShellProfile('gitbash', 'Git Bash', gitBash),
        scriptDirectory: dir.path,
      );
      final rc = p.join(dir.path, 'studio-bashrc.sh');
      final result = await Process.run(gitBash, [
        '--rcfile',
        rc,
        '-i',
        '-c',
        '__xs_armed=1; false; __xs_prompt; printf "%s" "\$PS1"; '
            'echo; alias fpg',
      ], stdoutEncoding: utf8);
      final out = _plain(result.stdout);
      expect(out, contains(r'\e]133;D;1'), reason: '${result.stderr}');
      expect(out, contains('✗ exit 1'));
      expect(out, contains('╰─'));
      expect(out, contains("alias fpg='flutter pub get'"));
    }, skip: windows && File(gitBash).existsSync() ? false : 'no Git Bash');

    test('cmd: the init script sets the prompt and macros', () async {
      integrateShell(
        const ShellProfile('cmd', 'Command Prompt', 'cmd.exe'),
        scriptDirectory: dir.path,
      );
      final init = p.join(dir.path, 'studio-cmd-init.cmd');
      final result = await Process.run('cmd.exe', [
        '/d',
        '/c',
        // Separate words: Dart would escape quotes inside one argument.
        'call', init, '&', 'set', 'PROMPT', '&', 'doskey', '/macros',
      ], stdoutEncoding: utf8);
      expect(result.stdout, contains(r'PROMPT=$E[90m╭─'));
      expect(result.stdout, contains(r'fpg=flutter pub get $*'));
    }, skip: !windows);
  });
}
