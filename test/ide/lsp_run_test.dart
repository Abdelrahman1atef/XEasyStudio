import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/lsp/dart_language_service.dart';
import 'package:xeasy_studio/src/lsp/json_rpc.dart';
import 'package:xeasy_studio/src/lsp/lsp_types.dart';
import 'package:xeasy_studio/src/run/output_links.dart';
import 'package:xeasy_studio/src/run/run_configuration.dart';
import 'package:xeasy_studio/src/run/tasks.dart';
import 'package:xeasy_studio/src/run/test_runner.dart';
import 'package:xeasy_studio/src/terminal/terminal_session.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';
import 'package:xeasy_studio/src/workspace/documents.dart';
import 'package:xeasy_studio/src/workspace/project_files.dart';

/// A scripted tool process for JSON-RPC tests.
class _FakeToolProcess implements ToolProcess {
  final stdoutController = StreamController<List<int>>();
  final written = <int>[];
  final _exit = Completer<int>();

  @override
  int get pid => 1;
  @override
  Stream<List<int>> get stdout => stdoutController.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => _exit.future;
  @override
  void write(List<int> bytes) => written.addAll(bytes);
  @override
  Future<void> closeStdin() async {}
  @override
  Future<void> kill() async {
    if (!_exit.isCompleted) _exit.complete(-1);
  }
}

class _FakePty implements PtyProcess {
  final out = StreamController<Uint8List>();
  final input = <String>[];
  final exit = Completer<int>();
  (int, int)? size;
  @override
  Stream<Uint8List> get output => out.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  void write(Uint8List data) => input.add(utf8.decode(data));
  @override
  void resize(int rows, int columns) => size = (rows, columns);
  @override
  void kill() {
    if (!exit.isCompleted) exit.complete(1);
  }
}

String? _flutterRoot() {
  final fromEnv = Platform.environment['FLUTTER_ROOT'];
  if (fromEnv != null) return fromEnv;
  // The test runner's Dart lives in <flutter>/bin/cache/dart-sdk/bin.
  final exe = Platform.resolvedExecutable;
  final marker = p.join('bin', 'cache', 'dart-sdk');
  final index = exe.indexOf(marker);
  return index > 0 ? exe.substring(0, index - 1) : null;
}

void main() {
  group('LSP framing', () {
    test('splits frames across chunks and joins split bodies', () {
      final reader = LspFrameReader();
      final a = LspFrameReader.frame({'id': 1, 'text': 'مرحبا'});
      final b = LspFrameReader.frame({'id': 2});
      final all = [...a, ...b];
      expect(reader.add(all.sublist(0, 10)), isEmpty);
      final got = reader.add(all.sublist(10));
      expect(got.map((s) => (jsonDecode(s) as Map)['id']), [1, 2]);
      expect((jsonDecode(got.first) as Map)['text'], 'مرحبا');
    });

    test(
      'requests resolve, errors throw, server requests are answered',
      () async {
        final process = _FakeToolProcess();
        final connection = JsonRpcConnection(
          process,
          onRequest: (method, params) async => {'echo': method},
        );
        final future = connection.request('ping', {'x': 1});
        final reader = LspFrameReader();
        final sent = jsonDecode(reader.add(process.written).single) as Map;
        expect(sent['method'], 'ping');
        process.stdoutController.add(
          LspFrameReader.frame({
            'jsonrpc': '2.0',
            'id': sent['id'],
            'result': 'pong',
          }),
        );
        expect(await future, 'pong');

        final failing = connection.request('bad', null);
        process.stdoutController.add(
          LspFrameReader.frame({
            'jsonrpc': '2.0',
            'id': 2,
            'error': {'code': -32601, 'message': 'nope'},
          }),
        );
        await expectLater(failing, throwsA(isA<LspException>()));

        process.written.clear();
        process.stdoutController.add(
          LspFrameReader.frame({
            'jsonrpc': '2.0',
            'id': 'srv1',
            'method': 'workspace/configuration',
            'params': {},
          }),
        );
        await Future<void>.delayed(Duration.zero);
        final answer =
            jsonDecode(LspFrameReader().add(process.written).single) as Map;
        expect(answer['id'], 'srv1');
        expect(answer['result'], {'echo': 'workspace/configuration'});
        await connection.close();
      },
    );
  });

  test('incremental change is the differing middle', () {
    final change = DartLanguageService.computeChange(
      'hello\nworld\n',
      'hello\nbig world\n',
    );
    expect(change['text'], 'big ');
    expect(change['range'], {
      'start': {'line': 1, 'character': 0},
      'end': {'line': 1, 'character': 0},
    });
    final deleted = DartLanguageService.computeChange('abc', 'ac');
    expect(deleted['text'], '');
    expect((deleted['range'] as Map)['end'], {'line': 0, 'character': 2});
  });

  test('LSP types', () {
    final edit = LspWorkspaceEdit.fromJson({
      'documentChanges': [
        {
          'textDocument': {'uri': 'file:///C:/a.dart', 'version': 1},
          'edits': [
            {
              'range': {
                'start': {'line': 0, 'character': 0},
                'end': {'line': 0, 'character': 1},
              },
              'newText': 'x',
            },
          ],
        },
        {'kind': 'create', 'uri': 'file:///C:/b.dart'},
      ],
    });
    expect(edit.fileCount, 1);
    final item = LspCompletionItem.fromJson({
      'label': 'build',
      'kind': 2,
      'insertText': r'build(${1:context})$0',
    });
    expect(item.kind, CompletionKind.method);
    expect(item.text, 'build(context)');
    final action = LspCodeAction.fromJson({
      'title': 'Wrap',
      'command': 'edit.wrap',
      'arguments': [1],
    });
    expect(action.command!.command, 'edit.wrap');
    expect(markupText({'kind': 'markdown', 'value': '**x**'}), '**x**');
  });

  group('DartLanguageService with the real analysis server (AC-044-2)', () {
    final flutter = _flutterRoot();
    final dart = flutter == null
        ? null
        : p.join(
            flutter,
            'bin',
            'cache',
            'dart-sdk',
            'bin',
            Platform.isWindows ? 'dart.exe' : 'dart',
          );
    final available = dart != null && File(dart).existsSync();

    test(
      'diagnostics, completion, definition, rename, format',
      () async {
        final dir = Directory.systemTemp.createTempSync('ide_lsp');
        addTearDown(() {
          try {
            dir.deleteSync(recursive: true);
          } on FileSystemException {
            // The server may hold a file for a moment.
          }
        });
        File(p.join(dir.path, 'pubspec.yaml'))
            .writeAsStringSync('name: demo\nenvironment:\n  sdk: ^3.0.0\n');
        final file = File(p.join(dir.path, 'lib', 'main.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'int twice(int value) => value * 2;\n\nvoid main() {\n  final result = twice(4);\n  print(result);\n  undefinedName;\n}\n',
          );
        final documents = DocumentStore(ProjectFileService(dir.path));
        final service = DartLanguageService(
          launcher: IoToolLauncher(),
          root: dir.path,
          documents: documents,
          dartExecutable: () => dart,
        );
        addTearDown(() async {
          await service.stop();
          documents.dispose();
        });
        await service.start();
        expect(
          service.state,
          LanguageServerState.ready,
          reason: service.problem,
        );
        final doc = await documents.open(file.path);

        final deadline = DateTime.now().add(const Duration(seconds: 60));
        while (service.diagnosticsOf(file.path).isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        final diagnostics = service.diagnosticsOf(file.path);
        expect(
          diagnostics.any(
            (d) =>
                d.severity == DiagnosticSeverity.error &&
                d.range.start.line == 5,
          ),
          isTrue,
        );

        // After "tw" in "twice(4)".
        final completion = await service.completion(file.path, 3, 19);
        // Functions are labelled "twice(...)"; filterText is the bare name.
        expect(completion.items.map((i) => i.filter), contains('twice'));

        final definition = await service.definition(file.path, 3, 18);
        expect(definition.single.range.start.line, 0);

        final rename = await service.rename(file.path, 0, 5, 'doubled');
        expect(rename!.changes.values.single, hasLength(2));

        doc.applyEdits([
          const TextRangeEdit(
            startLine: 3,
            startColumn: 0,
            endLine: 3,
            endColumn: 2,
            newText: '        ',
          ),
        ]);
        final formatted = await service.formatting(file.path);
        expect(formatted, isNotEmpty);
      },
      skip: available ? false : 'no Dart SDK found',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });

  group('run', () {
    test('output links: package, relative, absolute and MSBuild forms', () {
      final links = findLinks(
        '#0 main (package:demo/main.dart:12:5) and lib/a b.dart and lib\\x.dart:3 and C:\\p\\y.dart(4,2)',
      );
      expect(links.map((l) => '${l.target}|${l.line}|${l.column}'), [
        'package:demo/main.dart|12|5',
        'lib\\x.dart|3|null',
        'C:\\p\\y.dart|4|2',
      ]);
    });

    test('link resolver reads package_config.json', () {
      final dir = Directory.systemTemp.createTempSync('ide_links');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, 'lib', 'main.dart')).createSync(recursive: true);
      File(p.join(dir.path, '.dart_tool', 'package_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {'name': 'demo', 'rootUri': '../', 'packageUri': 'lib/'},
            ],
          }),
        );
      final resolver = LinkResolver(dir.path);
      expect(
        resolver.resolve('package:demo/main.dart'),
        p.join(dir.path, 'lib', 'main.dart'),
      );
      expect(
        resolver.resolve('lib/main.dart'),
        p.join(dir.path, 'lib', 'main.dart'),
      );
      expect(resolver.resolve('lib/missing.dart'), isNull);
    });

    test('run configuration arguments (AC-044-4)', () {
      const config = RunConfiguration(
        name: 'prod',
        target: 'lib/main_prod.dart',
        flavor: 'prod',
        mode: RunMode.release,
        dartDefines: {'API': 'https://x'},
        dartDefineFiles: ['.env.prod'],
        extraArgs: ['--verbose'],
      );
      expect(config.flutterArgs(includeMode: true), [
        '--release',
        '-t',
        'lib/main_prod.dart',
        '--flavor',
        'prod',
        '--dart-define=API=https://x',
        '--dart-define-from-file=.env.prod',
        '--verbose',
      ]);
      expect(splitArguments('a "b c" d'), ['a', 'b c', 'd']);
    });

    test(
      'run configurations: detection stays private, sharing writes .studio',
      () async {
        final dir = Directory.systemTemp.createTempSync('ide_runcfg');
        addTearDown(() => dir.deleteSync(recursive: true));
        File(p.join(dir.path, 'lib', 'main.dart')).createSync(recursive: true);
        File(p.join(dir.path, 'lib', 'main_dev.dart')).createSync();
        final store = RunConfigStore(
          root: dir.path,
          configDirectory: p.join(dir.path, '.cfg'),
        );
        await store.load();
        expect(store.configurations.map((c) => c.name), [
          'main.dart',
          'main_dev.dart',
        ]);
        store.select('main_dev.dart');
        await store.save(shared: false);
        expect(
          File(p.join(dir.path, '.studio', 'run.json')).existsSync(),
          isFalse,
        );
        store.put(store.selected!.copyWith(shared: true, flavor: 'dev'));
        await store.save();
        expect(
          File(p.join(dir.path, '.studio', 'run.json')).existsSync(),
          isTrue,
        );
        final again = RunConfigStore(
          root: dir.path,
          configDirectory: p.join(dir.path, '.cfg'),
        );
        await again.load();
        expect(again.selected!.name, 'main_dev.dart');
        expect(again.selected!.flavor, 'dev');
      },
    );

    test('project tasks and macros', () async {
      final dir = Directory.systemTemp.createTempSync('ide_tasks');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, 'Makefile')).writeAsStringSync(
        '.PHONY: gen\ngen:\n\tdart run x\nVAR := 1\nclean: gen\n',
      );
      File(p.join(dir.path, 'melos.yaml'))
          .writeAsStringSync('name: x\nscripts:\n  analyze: dart analyze\n');
      File(p.join(dir.path, 'tool', 'release.dart'))
          .createSync(recursive: true);
      final tasks = await detectProjectTasks(dir.path);
      expect(
        tasks.map((t) => t.title),
        containsAll([
          'make gen',
          'make clean',
          'melos run analyze',
          'dart run tool/release.dart',
        ]),
      );
      expect(tasks.map((t) => t.title), isNot(contains('make VAR')));
      final ctx = MacroContext(
        projectDir: dir.path,
        filePath: p.join(dir.path, 'lib', 'a.dart'),
        line: 3,
      );
      expect(
        expandMacros(r'$FileName$:$LineNumber$ in $FileRelativePath$', ctx),
        'a.dart:3 in ${p.join('lib', 'a.dart')}',
      );
      final tool = ExternalTool.fromJson(
        const ExternalTool(
          name: 'Lint',
          program: 'dart',
          arguments: r'analyze $FilePath$',
        ).toJson(),
      );
      expect(tool.arguments, r'analyze $FilePath$');
    });

    test('test runner parses --machine events', () {
      final session = TestSession();
      for (final line in [
        '{"type":"suite","suite":{"id":0,"path":"test/a_test.dart"}}',
        '{"type":"group","group":{"id":1,"suiteID":0,"parentID":null,"name":""}}',
        '{"type":"group","group":{"id":2,"suiteID":0,"parentID":1,"name":"math","line":3}}',
        '{"type":"testStart","test":{"id":3,"name":"math adds","suiteID":0,"groupIDs":[1,2],"line":4}}',
        '{"type":"testDone","testID":3,"result":"success","skipped":false,"hidden":false}',
        '{"type":"testStart","test":{"id":4,"name":"math fails","suiteID":0,"groupIDs":[1,2],"line":7}}',
        '{"type":"error","testID":4,"error":"Expected: 2","stackTrace":"x"}',
        '{"type":"testDone","testID":4,"result":"failure","skipped":false,"hidden":false}',
        'not json',
        '{"type":"done","success":false}',
      ]) {
        session.addLine(line);
      }
      expect((session.passed, session.failed, session.finished), (1, 1, true));
      final group = session.suites.single.children.single;
      expect(group.name, 'math');
      expect(group.children.first.shortName, 'adds');
      expect(group.effectiveState, TestState.failed);
      expect(
        session.failedTests.single.output.toString(),
        contains('Expected: 2'),
      );
      expect(
        findTestDeclarations(
          "void main() {\n  group('g', () {\n    test('t', () {});\n  });\n}",
        ).map((d) => d.$1),
        [0, 1, 2],
      );
    });
  });

  test('terminal session wires the PTY both ways', () async {
    final pty = _FakePty();
    final session = TerminalSession(
      profile: const ShellProfile('x', 'X', 'x.exe'),
      workingDirectory: '.',
      environment: const {},
      starter: (
        exe,
        args, {
        required workingDirectory,
        required environment,
        required rows,
        required columns,
      }) => pty,
    );
    session.start();
    pty.out.add(Uint8List.fromList(utf8.encode('hello مرحبا')));
    await Future<void>.delayed(Duration.zero);
    expect(
      session.terminal.buffer.lines[0].toString(),
      startsWith('hello مرحبا'),
    );
    session.terminal.textInput('ls');
    expect(pty.input, ['ls']);
    session.terminal.resize(100, 30);
    expect(pty.size, (30, 100));
    pty.exit.complete(0);
    await Future<void>.delayed(Duration.zero);
    expect(session.exitCode, 0);
    session.dispose();
  });
}
