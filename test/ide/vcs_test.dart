import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/vcs/git_graph.dart';
import 'package:xeasy_studio/src/vcs/git_models.dart';
import 'package:xeasy_studio/src/vcs/git_service.dart';
import 'package:xeasy_studio/src/vcs/line_diff.dart';
import 'package:xeasy_studio/src/vcs/merge_conflicts.dart';
import 'package:xeasy_studio/src/vcs/secret_files.dart';
import 'package:xeasy_studio/src/workbench/tool_launcher.dart';

String? _git() {
  for (final dir in (Platform.environment['PATH'] ?? '').split(
    Platform.isWindows ? ';' : ':',
  )) {
    final candidate = p.join(dir, Platform.isWindows ? 'git.exe' : 'git');
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void main() {
  group('parsers', () {
    test('status --porcelain=v2 -z', () {
      const out =
          '# branch.oid 1234567890abcdef1234567890abcdef12345678\x00'
          '# branch.head feature/x\x00'
          '# branch.upstream origin/feature/x\x00'
          '# branch.ab +2 -1\x00'
          '# stash 3\x00'
          '1 .M N... 100644 100644 100644 aaa bbb lib/main file.dart\x00'
          '1 A. N... 000000 100644 100644 000 ccc lib/new.dart\x00'
          '2 R. N... 100644 100644 100644 ddd eee R100 lib/renamed.dart\x00lib/old.dart\x00'
          'u UU N... 100644 100644 100644 100644 f1 f2 f3 lib/conflict.dart\x00'
          '? notes.txt\x00';
      final s = parseStatus(out);
      expect(s.branch, 'feature/x');
      expect(s.upstream, 'origin/feature/x');
      expect((s.ahead, s.behind, s.stashCount), (2, 1, 3));
      expect(s.files.map((f) => '${f.letter} ${f.path}'), [
        'M lib/main file.dart',
        'A lib/new.dart',
        'R lib/renamed.dart',
        'C lib/conflict.dart',
        'U notes.txt',
      ]);
      expect(s.files[0].staged, isFalse);
      expect(s.files[0].unstaged, isTrue);
      expect(s.files[1].staged, isTrue);
      expect(s.files[2].origPath, 'lib/old.dart');
      expect(s.hasConflicts, isTrue);
    });

    test('detached and initial', () {
      expect(
        parseStatus('# branch.oid abc\x00# branch.head (detached)\x00')
            .detached,
        isTrue,
      );
      expect(
        parseStatus('# branch.oid (initial)\x00# branch.head main\x00').initial,
        isTrue,
      );
    });

    test('branches, log, stashes, name-status, blame', () {
      final branches = parseBranches(
        'refs/heads/main\x00main\x00abc1234\x00origin/main\x00[ahead 1]\x00*\x001700000000\x00Fix it\n'
        'refs/remotes/origin/HEAD\x00origin/HEAD\x00abc\x00\x00\x00 \x000\x00x\n'
        'refs/remotes/origin/dev\x00origin/dev\x00def\x00\x00\x00 \x001700000000\x00Dev\n',
      );
      expect(branches.map((b) => b.name), ['main', 'origin/dev']);
      expect(branches.first.current, isTrue);
      expect(branches.last.localName, 'dev');

      final log = parseLog(
        'h1\x1fp1 p2\x1fAna\x1fa@x\x1f1700000000\x1fHEAD -> main, tag: v1\x1fMerge it\x1e\nh2\x1f\x1fBo\x1fb@x\x1f1700000000\x1f\x1fFirst\x1e',
      );
      expect(log.first.isMerge, isTrue);
      expect(log.first.refs, ['HEAD -> main', 'tag: v1']);
      expect(log.last.parents, isEmpty);

      expect(
        parseStashes('stash@{0}\x1fWIP on main: x\x1f1700000000\n').single.ref,
        'stash@{0}',
      );
      final files = parseNameStatusZ(
        'M\x00a.dart\x00R100\x00old.dart\x00new.dart\x00',
      );
      expect(files.map((f) => '${f.status}:${f.path}:${f.origPath}'), [
        'M:a.dart:null',
        'R:new.dart:old.dart',
      ]);

      final blame = parseBlame(
        '${'a' * 40} 1 1 2\nauthor Ana\nauthor-time 1700000000\nsummary First\nfilename x\n\tline one\n'
        '${'a' * 40} 2 2\n\tline two\n'
        '${'0' * 40} 3 3 1\nauthor Not Committed Yet\nauthor-time 1700000001\nsummary Version of x\nfilename x\n\tline three\n',
      );
      expect(blame.map((b) => b.author), ['Ana', 'Ana', 'Not Committed Yet']);
      expect(blame.last.uncommitted, isTrue);
    });
  });

  group('line diff', () {
    test('gutter marks: added, modified, deleted', () {
      const base = 'a\nb\nc\nd\n';
      final changes = lineChanges(base, 'a\nB\nc\nnew\nd\n');
      expect(changes.map((c) => '${c.kind.name}@${c.start}+${c.count}'), [
        'modified@1+1',
        'added@3+1',
      ]);
      final deleted = lineChanges(base, 'a\nd\n');
      expect(deleted.single.kind, LineChangeKind.deleted);
      expect(deleted.single.oldCount, 2);
    });

    test('revert puts the old lines back', () {
      const base = 'a\nb\nc\n';
      const now = 'a\nX\nY\nc\n';
      final change = lineChanges(base, now).single;
      final edit = revertEdit(change, base, now);
      final lines = now.split('\n');
      final result = [
        ...lines.sublist(0, edit.startLine),
        ...edit.newText.split('\n').where((l) => l.isNotEmpty),
        ...lines.sublist(edit.endLine),
      ].join('\n');
      expect(result, base);
    });

    test('side by side rows pair changes', () {
      final rows = sideBySideRows('a\nb\nc', 'a\nB\nB2\nc');
      expect(rows.map((r) => r.kind.name), [
        'equal',
        'change',
        'insert',
        'equal',
      ]);
      final (oldWords, newWords) = wordDiff('final x = 1;', 'final y = 1;');
      expect(oldWords.where((w) => w.changed).map((w) => w.text).join(), 'x');
      expect(newWords.where((w) => w.changed).map((w) => w.text).join(), 'y');
    });
  });

  group('merge conflicts', () {
    const text =
        'top\n<<<<<<< HEAD\nours\n||||||| base\nbase\n=======\ntheirs\n>>>>>>> feature\nbottom';
    test('parse and resolve', () {
      final region = parseConflicts(text).single;
      expect(region.ours, ['ours']);
      expect(region.base, ['base']);
      expect(region.theirs, ['theirs']);
      expect(region.theirsLabel, 'feature');
      expect(
        resolveConflict(text, 0, ConflictChoice.theirs),
        'top\ntheirs\nbottom',
      );
      expect(
        resolveConflict(text, 0, ConflictChoice.both),
        'top\nours\ntheirs\nbottom',
      );
      expect(resolveAll(text, ConflictChoice.ours), 'top\nours\nbottom');
    });
  });

  test('secret files (AC-044-6)', () {
    expect(secretReason('ios/AuthKey_ABC123.p8'), contains('API key'));
    expect(secretReason('certs/dist.p12'), isNotNull);
    expect(secretReason('.env'), isNotNull);
    expect(secretReason('.env.example'), isNull);
    expect(secretReason('lib/main.dart'), isNull);
    expect(ignorePatternFor('ios/AuthKey_ABC.p8'), '*.p8');
  });

  test('graph lanes keep straight lines', () {
    GitCommit c(String h, List<String> parents) => GitCommit(
      hash: h,
      parents: parents,
      author: '',
      email: '',
      time: DateTime(2026),
      refs: const [],
      subject: h,
    );
    final rows = layoutGraph([
      c('m', ['a', 'b']),
      c('b', ['a']),
      c('a', ['root']),
      c('root', []),
    ]);
    expect(rows.map((r) => r.column), [0, 1, 0, 0]);
    expect(rows.first.after, ['a', 'b']);
    expect(rows.last.after, isEmpty);
  });

  group('GitService with real git', () {
    final git = _git();
    late Directory dir;
    late GitService service;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('ide_git');
      service = GitService(
        launcher: IoToolLauncher(),
        root: dir.path,
        gitExecutable: () => git,
      );
      final launcher = IoToolLauncher();
      Future<void> run(List<String> args) async {
        final r = await launcher.run(git!, args, workingDirectory: dir.path);
        expect(r.ok, isTrue, reason: r.message);
      }

      await run(['init', '-q', '-b', 'main']);
      await run(['config', 'user.email', 'ide@test.local']);
      await run(['config', 'user.name', 'IDE Test']);
      await run(['config', 'commit.gpgsign', 'false']);
    });
    tearDown(() {
      service.dispose();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // git may still hold a handle on Windows for a moment.
      }
    });

    test(
      'commit, branch, merge, conflict, stash, log, blame (AC-044-5)',
      () async {
        final file = File(p.join(dir.path, 'a.txt'))
          ..writeAsStringSync('one\n');
        await service.refresh();
        expect(service.isRepo, isTrue);
        expect(service.statusOf(file.path)?.state, GitFileState.untracked);

        expect(
          (await service.commit('first', absolutePaths: [file.path])).ok,
          isTrue,
        );
        expect(service.status.files, isEmpty);
        expect(service.status.branch, 'main');

        expect((await service.createBranch('feature')).ok, isTrue);
        file.writeAsStringSync('feature\n');
        expect(
          (await service.commit('on feature', absolutePaths: [file.path])).ok,
          isTrue,
        );
        expect((await service.checkout('main')).ok, isTrue);
        file.writeAsStringSync('main\n');
        expect(
          (await service.commit('on main', absolutePaths: [file.path])).ok,
          isTrue,
        );

        final merge = await service.merge('feature');
        expect(
          merge.ok,
          isFalse,
          reason: 'both branches changed the same line',
        );
        expect(service.status.hasConflicts, isTrue);
        expect(service.operationInProgress, 'merge');
        final text = file.readAsStringSync().replaceAll('\r\n', '\n');
        file.writeAsStringSync(resolveAll(text, ConflictChoice.theirs));
        expect((await service.markResolved([file.path])).ok, isTrue);
        expect(
          (await service.continueOperation()).ok,
          isTrue,
          reason: service.lastError,
        );
        expect(service.operationInProgress, isNull);
        expect(file.readAsStringSync().trim(), 'feature');

        file.writeAsStringSync('work in progress\n');
        expect((await service.stash('wip')).ok, isTrue);
        expect(file.readAsStringSync().trim(), 'feature');
        final stashes = await service.stashes();
        expect(stashes.single.message, contains('wip'));
        expect((await service.stashPop(stashes.single.ref)).ok, isTrue);
        expect(file.readAsStringSync().trim(), 'work in progress');

        final log = await service.log(branch: 'main');
        expect(log.first.isMerge, isTrue);
        expect(layoutGraph(log).first.after, hasLength(2));
        expect(await service.fileAt('HEAD', file.path), 'feature\n');

        final blame = await service.blame(
          file.path,
          contents: 'feature\nnew line\n',
        );
        expect(blame, hasLength(2));
        expect(blame.last.uncommitted, isTrue);

        expect((await service.discard([file.path])).ok, isTrue);
        expect(file.readAsStringSync().trim(), 'feature');
        expect(
          service.branches.map((b) => b.name),
          containsAll(['main', 'feature']),
        );
      },
      skip: git == null ? 'git is not installed' : false,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
