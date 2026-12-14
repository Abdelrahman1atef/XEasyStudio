import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/run/output_links.dart';
import 'package:xeasy_studio/src/terminal/terminal_links.dart';
import 'package:xterm/xterm.dart';

Terminal _screen(String text, {int width = 40}) => Terminal()
  ..resize(width, 10)
  ..write(text);

void main() {
  group('findWebLinks', () {
    test('finds http and https links and drops trailing punctuation', () {
      final links = findWebLinks(
        'See https://flutter.dev/docs, or (http://x.io/a_(b)). Done.',
      );
      expect(links.map((l) => l.target), [
        'https://flutter.dev/docs',
        'http://x.io/a_(b)',
      ]);
    });

    test('a bare scheme is not a link', () {
      expect(findWebLinks('https:// nothing'), isEmpty);
    });
  });

  group('terminal links', () {
    test('Ctrl+click cell on a file reference finds it with its line', () {
      final t = _screen('error at lib/main.dart:3:5 here');
      final hit = linkAt(t, const CellOffset(12, 0));
      expect(hit, isNotNull);
      expect(hit!.web, isFalse);
      expect(hit.link.target, 'lib/main.dart');
      expect(hit.link.line, 3);
      expect(hit.link.column, 5);
    });

    test('a cell outside any link finds nothing', () {
      final t = _screen('error at lib/main.dart:3 here');
      expect(linkAt(t, const CellOffset(2, 0)), isNull);
    });

    test('a URL is a web link, and a path inside it is not separate', () {
      final t = _screen('open https://x.io/lib/main.dart now');
      final hit = linkAt(t, const CellOffset(25, 0));
      expect(hit!.web, isTrue);
      expect(hit.link.target, 'https://x.io/lib/main.dart');
      expect(linksInRows(t, 0, 0), hasLength(1));
    });

    test('a link wrapped over two rows is found from either row', () {
      // 20 columns: the URL starts on row 0 and ends on row 1.
      final t = _screen('go: https://example.com/abc/def', width: 20);
      final fromSecond = linkAt(t, const CellOffset(3, 1));
      expect(fromSecond?.link.target, 'https://example.com/abc/def');
      expect(fromSecond!.cells, hasLength(2));
      expect(fromSecond.cells.first, (row: 0, start: 4, end: 20));
      expect(fromSecond.cells.last, (row: 1, start: 0, end: 11));
    });

    test('linksInRows lists each logical line once', () {
      final t = _screen('a lib/a.dart:1\r\nb lib/b.dart:2\r\n');
      expect(linksInRows(t, 0, 5).map((l) => l.link.target), [
        'lib/a.dart',
        'lib/b.dart',
      ]);
    });
  });
}
