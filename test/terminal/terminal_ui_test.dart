import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/features/terminal/quick_commands.dart';
import 'package:xeasy_studio/features/terminal/terminal_crt.dart';
import 'package:xeasy_studio/src/terminal/terminal_session.dart';
import 'package:xeasy_studio/src/workbench/ide_settings.dart';

class _FakePty implements PtyProcess {
  final out = StreamController<Uint8List>();
  final written = <String>[];
  final _exit = Completer<int>();

  @override
  Stream<Uint8List> get output => out.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  void write(Uint8List data) => written.add(utf8.decode(data));
  @override
  void resize(int rows, int columns) {}
  @override
  void kill() {}
}

TerminalSession _session(_FakePty pty) => TerminalSession(
  profile: const ShellProfile('powershell', 'PowerShell', 'powershell.exe'),
  workingDirectory: '.',
  environment: const {},
  starter: (
    _,
    _, {
    required workingDirectory,
    required environment,
    required rows,
    required columns,
  }) => pty,
);

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('busy turns on with output and off after a quiet moment', (
    tester,
  ) async {
    final pty = _FakePty();
    final session = _session(pty)..start();
    expect(session.busy.value, isFalse);
    pty.out.add(Uint8List.fromList(utf8.encode('hello')));
    await tester.pump();
    expect(session.busy.value, isTrue);
    expect(session.outputTick.value, 1);
    expect(session.terminal.buffer.lines[0].toString(), startsWith('hello'));
    await tester.pump(TerminalSession.busyFor);
    expect(session.busy.value, isFalse);
    session.dispose();
  });

  testWidgets('a Windows exe path as title keeps the tab name', (tester) async {
    final pty = _FakePty();
    final session = _session(pty)..title = 'Local';
    session.start();
    pty.out.add(
      Uint8List.fromList(
        utf8.encode(
          '\x1b]0;C:\\WINDOWS\\System32\\WindowsPowerShell\\v1.0\\'
          'powershell.exe\x07',
        ),
      ),
    );
    await tester.pump();
    expect(session.title, 'Local');
    pty.out.add(Uint8List.fromList(utf8.encode('\x1b]0;build\x07')));
    await tester.pump();
    expect(session.title, 'build');
    await tester.pump(TerminalSession.busyFor);
    session.dispose();
  });

  group('terminal settings', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('term-settings'));
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'the IDE colours are the default; an old saved CRT choice is ignored',
      () async {
        File(p.join(dir.path, 'ide-settings.json'))
            .writeAsStringSync(jsonEncode({'terminalCrt': true}));
        final s = await IdeSettings.load(dir.path);
        expect(s.terminalCrt, isFalse);
        expect(s.terminalShellIntegration, isTrue);
        expect(s.toJson()['terminalCrtStyle'], isFalse);
      },
    );

    test('CRT options and quick commands are restored', () async {
      File(p.join(dir.path, 'ide-settings.json')).writeAsStringSync(
        jsonEncode({
          'terminalCrtStyle': true,
          'terminalPhosphor': 'amber',
          'terminalScanlines': false,
          'terminalCommands': [
            {'label': 'win', 'command': 'flutter build windows'},
            {'label': 'bad'},
            {'label': 'empty', 'command': '  '},
            'junk',
          ],
        }),
      );
      final s = await IdeSettings.load(dir.path);
      expect(s.terminalCrt, isTrue);
      expect(s.terminalPhosphor, 'amber');
      expect(s.terminalScanlines, isFalse);
      expect(s.terminalCommands, [
        {'label': 'win', 'command': 'flutter build windows'},
      ]);
      expect(s.toJson()['terminalCommands'], s.terminalCommands);
    });

    test('wrong values fall back to the defaults', () async {
      File(p.join(dir.path, 'ide-settings.json')).writeAsStringSync(
        jsonEncode({
          'terminalCrtStyle': 'yes',
          'terminalPhosphor': 'purple',
          'terminalCommands': 5,
        }),
      );
      final s = await IdeSettings.load(dir.path);
      expect(s.terminalCrt, isFalse);
      expect(s.terminalPhosphor, 'green');
      expect(s.terminalScanlines, isTrue);
      expect(s.terminalCommands, isEmpty);
    });
  });

  group('quick commands bar', () {
    testWidgets('click runs the command, Shift+click only types it', (
      tester,
    ) async {
      final sent = <(String, bool)>[];
      await tester.pumpWidget(
        _host(
          QuickCommandsBar(
            settings: IdeSettings(),
            chrome: TerminalChrome.crt('green'),
            onCommand: (c, {required run}) => sent.add((c, run)),
          ),
        ),
      );
      await tester.tap(find.text('pub get'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.text('clean'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(sent, [('flutter pub get', true), ('flutter clean', false)]);
    });

    testWidgets('"+" saves a new command and shows it as a chip', (
      tester,
    ) async {
      final settings = IdeSettings();
      final sent = <String>[];
      await tester.pumpWidget(
        _host(
          ListenableBuilder(
            listenable: settings,
            builder: (_, _) => QuickCommandsBar(
              settings: settings,
              chrome: TerminalChrome.crt('amber'),
              onCommand: (c, {required run}) => sent.add(c),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('quick-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('quick-label')), 'win');
      await tester.enterText(
        find.byKey(const Key('quick-command')),
        'flutter build windows',
      );
      await tester.tap(find.byKey(const Key('quick-save')));
      await tester.pumpAndSettle();
      expect(settings.terminalCommands, [
        {'label': 'win', 'command': 'flutter build windows'},
      ]);
      await tester.tap(find.text('win'));
      expect(sent, ['flutter build windows']);
    });
  });

  group('CRT look', () {
    testWidgets('overlay paints, flickers and never blocks clicks', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        _host(
          Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: const Key('under'),
                  onTap: () => taps++,
                  child: const ColoredBox(color: Colors.black),
                ),
              ),
              Positioned.fill(
                child: CrtOverlay(
                  chrome: TerminalChrome.crt('green'),
                  scanlines: true,
                  flickerKey: 1,
                ),
              ),
            ],
          ),
        ),
      );
      expect(find.byKey(const Key('crt-overlay')), findsOneWidget);
      await tester.tap(find.byKey(const Key('under')), warnIfMissed: false);
      expect(taps, 1);
      await tester.pumpAndSettle();
    });

    testWidgets('boot screen types its lines, then calls onDone', (
      tester,
    ) async {
      var done = false;
      await tester.pumpWidget(
        _host(
          CrtBootSplash(
            chrome: TerminalChrome.crt('green'),
            lines: crtBootLines(shell: 'PowerShell', folder: 'my_app'),
            onDone: () => done = true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.textContaining('PowerShell'), findsOneWidget);
      expect(find.textContaining('my_app'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });

    test('phosphor themes differ and keep a dark background', () {
      final green = crtTheme('green');
      final amber = crtTheme('amber');
      expect(green.foreground, isNot(amber.foreground));
      expect(green.background.computeLuminance(), lessThan(0.02));
      expect(amber.background.computeLuminance(), lessThan(0.02));
    });
  });
}
