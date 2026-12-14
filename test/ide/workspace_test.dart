import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/env/dotenv.dart';
import 'package:xeasy_studio/src/workspace/documents.dart';
import 'package:xeasy_studio/src/workspace/file_index.dart';
import 'package:xeasy_studio/src/workspace/local_history.dart';
import 'package:xeasy_studio/src/workspace/project_files.dart';
import 'package:xeasy_studio/src/workspace/text_codec.dart';
import 'package:xeasy_studio/src/workspace/text_search.dart';

void main() {
  group('TextCodec (AC-044-1: encoding and line endings kept)', () {
    test('UTF-8 with CRLF round-trips, Arabic included', () {
      const raw = 'مرحبا\r\nسطر ثاني\r\n';
      final decoded = TextCodec.decode(utf8.encode(raw));
      expect(decoded.text, 'مرحبا\nسطر ثاني\n');
      expect(decoded.lineEnding, LineEnding.crlf);
      expect(decoded.encoding, TextEncodingKind.utf8);
      final back = TextCodec.encode(
        decoded.text,
        encoding: decoded.encoding,
        lineEnding: decoded.lineEnding,
      );
      expect(utf8.decode(back), raw);
    });

    test('BOMs, UTF-16 and Latin-1 fallback', () {
      final bom = TextCodec.decode([0xEF, 0xBB, 0xBF, ...utf8.encode('a\nb')]);
      expect(bom.encoding, TextEncodingKind.utf8Bom);
      expect(TextCodec.encode(bom.text, encoding: bom.encoding).take(3), [
        0xEF,
        0xBB,
        0xBF,
      ]);
      final utf16 = TextCodec.decode([0xFF, 0xFE, 0x61, 0x00, 0x0A, 0x00]);
      expect(utf16.text, 'a\n');
      expect(utf16.encoding, TextEncodingKind.utf16le);
      final latin = TextCodec.decode([0x63, 0x61, 0x66, 0xE9]);
      expect(latin.encoding, TextEncodingKind.latin1);
      expect(latin.text, 'café');
      expect(TextCodec.decode([0x00, 0x01, 0x02]).binary, isTrue);
    });

    test('mixed endings pick the most common', () {
      expect(TextCodec.detectLineEnding('a\r\nb\r\nc\n'), LineEnding.crlf);
      expect(TextCodec.detectLineEnding('a\nb\nc\r\n'), LineEnding.lf);
      expect(TextCodec.detectLineEnding('single'), LineEnding.lf);
    });
  });

  group('ProjectFileService', () {
    late Directory dir;
    late ProjectFileService files;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('ide_files');
      Directory(p.join(dir.path, 'lib')).createSync();
      Directory(p.join(dir.path, 'build')).createSync();
      Directory(p.join(dir.path, '.git')).createSync();
      File(p.join(dir.path, 'lib', 'main.dart'))
          .writeAsStringSync('void main() {}\n');
      files = ProjectFileService(dir.path);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('paths may not leave the project (§4.4)', () {
      expect(files.contains(p.join(dir.path, 'lib', 'main.dart')), isTrue);
      expect(files.contains(p.join(dir.path, 'new', 'file.dart')), isTrue);
      expect(
        () => files.checked(p.join(dir.path, '..', 'outside.txt')),
        throwsA(isA<OutsideProjectException>()),
      );
      expect(
        () => files.checked('../outside.txt'),
        throwsA(isA<OutsideProjectException>()),
      );
    });

    test('lists folders first, hides .git, marks build excluded', () async {
      final entries = await files.list(dir.path);
      expect(entries.map((e) => e.name), ['build', 'lib']);
      expect(entries.first.excluded, isTrue);
    });

    test('create, rename and reject bad names', () async {
      final created = await files.createFile(p.join(dir.path, 'lib'), 'a.dart');
      expect(File(created).existsSync(), isTrue);
      await expectLater(
        files.createFile(p.join(dir.path, 'lib'), 'a.dart'),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        files.createFile(dir.path, 'bad?.dart'),
        throwsA(isA<FileSystemException>()),
      );
      final renamed = await files.rename(created, 'b.dart');
      expect(p.basename(renamed), 'b.dart');
      expect(File(created).existsSync(), isFalse);
    });

    test('delete removes the file (recycle bin needs a launcher)', () async {
      final path = p.join(dir.path, 'lib', 'main.dart');
      final result = await files.delete(path);
      expect(result.recycled, isFalse);
      expect(File(path).existsSync(), isFalse);
      await expectLater(
        files.delete(dir.path),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('DocumentStore', () {
    late Directory dir;
    late DocumentStore store;
    late String path;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('ide_docs');
      path = p.join(dir.path, 'a.dart');
      File(path).writeAsBytesSync(utf8.encode('one\r\ntwo\r\n'));
      store = DocumentStore(
        ProjectFileService(dir.path),
        history: LocalHistory(Directory(p.join(dir.path, '.hist'))),
      );
    });
    tearDown(() {
      store.dispose();
      dir.deleteSync(recursive: true);
    });

    test('edit, save keeps CRLF, dirty flag follows the text', () async {
      final doc = await store.open(path);
      expect(identical(await store.open(path), doc), isTrue);
      expect(doc.dirty, isFalse);
      doc.applyEdits([
        const TextRangeEdit(
          startLine: 0,
          startColumn: 0,
          endLine: 0,
          endColumn: 3,
          newText: 'ONE',
        ),
      ]);
      expect(doc.text, 'ONE\ntwo\n');
      expect(doc.dirty, isTrue);
      await store.save(doc);
      expect(doc.dirty, isFalse);
      expect(utf8.decode(File(path).readAsBytesSync()), 'ONE\r\ntwo\r\n');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final history = await store.history!.revisions(path);
      expect(history, hasLength(1));
      expect(await history.first.read(), 'ONE\ntwo\n');
    });

    test('outside changes reload clean files and flag dirty ones', () async {
      final doc = await store.open(path);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      File(path).writeAsStringSync('changed outside\n');
      await store.checkExternalChanges();
      expect(doc.text, 'changed outside\n');
      expect(doc.lineEnding, LineEnding.lf);

      doc.applyEdits([
        const TextRangeEdit(
          startLine: 0,
          startColumn: 0,
          endLine: 0,
          endColumn: 0,
          newText: 'x',
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      File(path).writeAsStringSync('again outside!\n');
      await store.checkExternalChanges();
      expect(doc.externalChange, isTrue);
      expect(
        doc.text,
        startsWith('x'),
        reason: 'unsaved edits are never dropped',
      );
    });

    test('binary and huge files are refused', () async {
      final bin = p.join(dir.path, 'x.bin');
      File(bin).writeAsBytesSync([0, 1, 2, 3]);
      await expectLater(store.open(bin), throwsA(isA<BinaryFileException>()));
    });

    test('events fire in order', () async {
      final kinds = <DocumentEventKind>[];
      store.events.listen((e) => kinds.add(e.kind));
      final doc = await store.open(path);
      doc.applyEdits([
        const TextRangeEdit(
          startLine: 0,
          startColumn: 0,
          endLine: 0,
          endColumn: 0,
          newText: 'z',
        ),
      ]);
      await store.save(doc);
      store.close(doc);
      expect(kinds, [
        DocumentEventKind.opened,
        DocumentEventKind.changed,
        DocumentEventKind.saved,
        DocumentEventKind.closed,
      ]);
    });
  });

  group('BackupStore', () {
    test('keeps unsaved text and forgets it after save', () async {
      final dir = Directory.systemTemp.createTempSync('ide_backup');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'a.txt');
      File(path).writeAsStringSync('a');
      final backups = BackupStore(Directory(p.join(dir.path, 'b')));
      final store = DocumentStore(
        ProjectFileService(dir.path),
        backups: backups,
      );
      final doc = await store.open(path);
      doc.applyEdits([
        const TextRangeEdit(
          startLine: 0,
          startColumn: 1,
          endLine: 0,
          endColumn: 1,
          newText: 'bc',
        ),
      ]);
      await backups.writeNow(store);
      final pending = await backups.pending();
      expect(pending.single.text, 'abc');
      await store.save(doc);
      expect(await backups.pending(), isEmpty);
      store.dispose();
    });
  });

  group('FileIndex and TextSearch', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('ide_search');
      Directory(p.join(dir.path, 'lib', 'src')).createSync(recursive: true);
      Directory(p.join(dir.path, 'build')).createSync();
      File(p.join(dir.path, 'lib', 'main.dart'))
          .writeAsStringSync('void main() {\n  runApp(App());\n}\n');
      File(p.join(dir.path, 'lib', 'src', 'app.dart'))
          .writeAsStringSync('class App {}\n// App here\n');
      File(p.join(dir.path, 'build', 'gen.dart'))
          .writeAsStringSync('class App {}\n');
      File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('the index skips excluded folders', () {
      final result = FileIndex.scanSync(dir.path);
      expect(result.files, [
        'lib/main.dart',
        'lib/src/app.dart',
        'pubspec.yaml',
      ]);
    });

    test('search with mask, whole word, regex and unsaved overrides', () {
      final files = FileIndex.scanSync(dir.path).files;
      final hits = TextSearch.runSync(
        dir.path,
        files,
        const SearchQuery('App', caseSensitive: true, fileMask: '*.dart'),
      );
      expect(hits.matches.map((m) => '${m.path}:${m.line}:${m.column}'), [
        'lib/main.dart:1:5',
        'lib/main.dart:1:9',
        'lib/src/app.dart:0:6',
        'lib/src/app.dart:1:3',
      ]);
      final word = TextSearch.runSync(
        dir.path,
        files,
        const SearchQuery('app', wholeWord: true),
      );
      expect(word.matches, hasLength(3));
      final bad = TextSearch.runSync(
        dir.path,
        files,
        const SearchQuery('(', regex: true),
      );
      expect(bad.error, isNotNull);
      final overridden = TextSearch.runSync(
        dir.path,
        files,
        const SearchQuery('zebra'),
        overrides: {'lib/main.dart': 'zebra'},
      );
      expect(overridden.matches.single.path, 'lib/main.dart');
      final folder = TextSearch.runSync(
        dir.path,
        files,
        const SearchQuery('App', folder: 'lib/src'),
      );
      expect(
        folder.matches.every((m) => m.path.startsWith('lib/src/')),
        isTrue,
      );
    });

    test('replace with groups', () {
      final (text, count) = TextSearch.replace(
        'foo1 foo2',
        const SearchQuery(r'foo(\d)', regex: true),
        r'bar$1',
      );
      expect(text, 'bar1 bar2');
      expect(count, 2);
      final (plain, n) = TextSearch.replace(
        r'a.b a.b',
        const SearchQuery('a.b'),
        r'$1',
      );
      expect(plain, r'$1 $1');
      expect(n, 2);
    });
  });

  test('languageOf', () {
    expect(languageOf('lib/main.dart'), 'dart');
    expect(languageOf('ios/Podfile'), 'ruby');
    expect(languageOf('ios/Runner/Info.plist'), 'xml');
    expect(languageOf('.env.prod'), 'properties');
    expect(isImagePath('assets/icon.PNG'), isTrue);
  });

  test('parseDotEnv', () {
    expect(
      parseDotEnv(
        '# c\nA=1\nexport B="two words"\nC=x # note\nbad line\n1X=no\n',
      ),
      {'A': '1', 'B': 'two words', 'C': 'x'},
    );
  });
}
