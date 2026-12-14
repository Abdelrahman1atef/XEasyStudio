// Performance checks against spec 044 §4.5, on this PC. They also run in
// the normal suite with loose limits (slow CI machines); the measured times
// print so the phase notes can record them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/vcs/git_service.dart';
import 'package:xeasy_studio/src/vcs/line_diff.dart';
import 'package:xeasy_studio/src/workbench/fuzzy.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';
import 'package:xeasy_studio/src/workspace/documents.dart';
import 'package:xeasy_studio/src/workspace/file_index.dart';
import 'package:xeasy_studio/src/workspace/project_files.dart';
import 'package:xeasy_studio/src/workspace/text_search.dart';

String? _git() {
  for (final dir in (Platform.environment['PATH'] ?? '').split(';')) {
    final candidate = p.join(dir, 'git.exe');
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

int _ms(Stopwatch s) => s.elapsedMilliseconds;

void main() {
  late Directory dir;
  final results = <String, int>{};

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('ide_perf');
    // 2,000 files in 40 folders, like a medium Flutter app.
    for (var f = 0; f < 40; f++) {
      final folder = Directory(p.join(dir.path, 'lib', 'feature_$f'))
        ..createSync(recursive: true);
      for (var i = 0; i < 50; i++) {
        File(p.join(folder.path, 'widget_${f}_$i.dart')).writeAsStringSync(
          'import "package:flutter/material.dart";\n\nclass Widget${f}x$i extends StatelessWidget {\n'
          '  const Widget${f}x$i({super.key});\n  @override\n  Widget build(BuildContext context) => const Text("item $i");\n}\n',
        );
      }
    }
    final big = StringBuffer();
    for (var i = 0; i < 10000; i++) {
      big.writeln('  final value$i = compute($i) + ${i * 3}; // line $i');
    }
    File(p.join(dir.path, 'lib', 'big.dart'))
        .writeAsStringSync('void main() {\n$big}\n');
  });

  tearDownAll(() {
    // ignore: avoid_print
    print('spec 044 §4.5 measurements (ms): $results');
    dir.deleteSync(recursive: true);
  });

  test('file index of 2,000 files (target: tree < 1 s)', () {
    final s = Stopwatch()..start();
    final index = FileIndex.scanSync(dir.path);
    results['index2000'] = _ms(s);
    expect(index.files.length, 2001);
    expect(_ms(s), lessThan(5000));
  });

  test('Search Everywhere ranking over 2,000 files (target < 150 ms)', () {
    final files = FileIndex.scanSync(dir.path).files;
    final s = Stopwatch()..start();
    final ranked = fuzzyRank('wid1220', files, (f) => f);
    results['fuzzy2000'] = _ms(s);
    expect(ranked, isNotEmpty);
    expect(_ms(s), lessThan(1000));
  });

  test('open a 10,000-line file (target < 300 ms)', () async {
    final store = DocumentStore(ProjectFileService(dir.path));
    final s = Stopwatch()..start();
    final doc = await store.open(p.join(dir.path, 'lib', 'big.dart'));
    results['open10k'] = _ms(s);
    expect(doc.controller.lineCount, 10003);
    final t = Stopwatch()..start();
    for (var i = 0; i < 50; i++) {
      doc.applyEdits([
        TextRangeEdit(
          startLine: 5000,
          startColumn: 0,
          endLine: 5000,
          endColumn: 0,
          newText: 'x',
        ),
      ]);
    }
    // One keystroke's model work, averaged over 50.
    results['edit10kAvgMicros'] = t.elapsedMicroseconds ~/ 50;
    expect(_ms(s), lessThan(3000));
    store.dispose();
  });

  test('git gutter diff of a 10,000-line file', () {
    final text = File(p.join(dir.path, 'lib', 'big.dart')).readAsStringSync();
    final changed = text.replaceFirst('value5000', 'renamed5000');
    final s = Stopwatch()..start();
    final changes = lineChanges(text, changed);
    results['gutterDiff10k'] = _ms(s);
    expect(changes, hasLength(1));
    expect(_ms(s), lessThan(2000));
  });

  test('find in files over 2,000 files', () {
    final files = FileIndex.scanSync(dir.path).files;
    final s = Stopwatch()..start();
    final hits = TextSearch.runSync(
      dir.path,
      files,
      const SearchQuery('item 42'),
    );
    results['findInFiles2000'] = _ms(s);
    expect(hits.matches, hasLength(40));
    expect(_ms(s), lessThan(10000));
  });

  test('git status on a 2,000-file repository (target < 500 ms)', () async {
    final git = _git();
    final launcher = IoToolLauncher();
    await launcher.run(git!, ['init', '-q'], workingDirectory: dir.path);
    await launcher.run(git, ['add', '-A'], workingDirectory: dir.path);
    await launcher.run(git, [
      '-c',
      'user.email=a@b',
      '-c',
      'user.name=a',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '-q',
      '-m',
      'x',
    ], workingDirectory: dir.path);
    File(p.join(dir.path, 'lib', 'feature_1', 'widget_1_1.dart'))
        .writeAsStringSync('changed\n');
    final service = GitService(
      launcher: launcher,
      root: dir.path,
      gitExecutable: () => git,
    );
    await service.refresh(); // Warms up (repository root).
    final s = Stopwatch()..start();
    await service.refresh();
    results['gitStatus2000'] = _ms(s);
    expect(service.status.files, hasLength(1));
    expect(_ms(s), lessThan(5000));
    service.dispose();
  }, skip: _git() == null ? 'git is not installed' : false);
}
