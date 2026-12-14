import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/package.dart';

void main() {
  test('apps/studio is accepted; a folder without the app is refused', () {
    expect(studioFolderProblem(Directory.current.path), isNull);
    final empty = Directory.systemTemp.createTempSync('pkg_');
    addTearDown(() => empty.deleteSync(recursive: true));
    expect(studioFolderProblem(empty.path), contains('apps/studio'));
  });

  test('packaging never needs, builds or copies the CLI', () {
    final source = File(p.join('tool', 'package.dart')).readAsStringSync();
    expect(source, isNot(contains('build_xcross')));
    expect(source, isNot(contains("'packages', 'xcross'")));
    expect(source, isNot(contains('--skip-cli')));
    expect(source, isNot(contains("'xcross')")));
  });
}
