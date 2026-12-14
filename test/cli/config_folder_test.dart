import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/host/host_platform.dart';

/// The settings folder was called "XCross Studio" before the product was
/// renamed: it holds the licence, sign-in, signing accounts, settings and the
/// managed engine, so it is moved, never recreated.
void main() {
  late Directory base;
  setUp(() => base = Directory.systemTemp.createTempSync('config-folder-'));
  tearDown(() {
    if (base.existsSync()) base.deleteSync(recursive: true);
  });

  const name = 'XEasy Studio';
  const legacy = 'XCross Studio';
  String at(String folder) => p.join(base.path, folder);

  void legacyWith(Map<String, String> files) {
    for (final entry in files.entries) {
      final file = File(p.join(at(legacy), entry.key))
        ..createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
  }

  test('a new install uses the new name', () {
    expect(
      resolveConfigFolder(p.context, base.path, name: name, legacy: legacy),
      at(name),
    );
    expect(
      migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
      isFalse,
    );
    expect(Directory(at(legacy)).existsSync(), isFalse);
  });

  test('the old folder moves with everything in it, once', () {
    legacyWith({
      'licence.json': 'L',
      'signing-accounts.json': 'S',
      'xcross/bin/xcross.exe': 'E',
      'ide-history/a.txt': 'H',
    });
    expect(
      migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
      isTrue,
    );
    expect(Directory(at(legacy)).existsSync(), isFalse);
    expect(File(p.join(at(name), 'licence.json')).readAsStringSync(), 'L');
    expect(
      File(p.join(at(name), 'signing-accounts.json')).readAsStringSync(),
      'S',
    );
    expect(
      File(p.join(at(name), 'xcross', 'bin', 'xcross.exe')).readAsStringSync(),
      'E',
    );
    expect(
      File(p.join(at(name), 'ide-history', 'a.txt')).readAsStringSync(),
      'H',
    );
    expect(
      resolveConfigFolder(p.context, base.path, name: name, legacy: legacy),
      at(name),
    );
    // A second start has nothing left to move.
    expect(
      migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
      isFalse,
    );
  });

  test('when both exist the new one wins and nothing is touched', () {
    legacyWith({'licence.json': 'old'});
    Directory(at(name)).createSync();
    expect(
      migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
      isFalse,
    );
    expect(File(p.join(at(legacy), 'licence.json')).existsSync(), isTrue);
    expect(
      resolveConfigFolder(p.context, base.path, name: name, legacy: legacy),
      at(name),
    );
  });

  test('a folder in use is not moved: it keeps being used, no error', () {
    legacyWith({'licence.json': 'L'});
    // Windows refuses to rename a folder with an open file in it, as when
    // the engine (xcross.exe) or an older Studio still runs from there.
    final open = File(p.join(at(legacy), 'licence.json'))
        .openSync(mode: FileMode.append);
    try {
      expect(
        migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
        isFalse,
      );
      expect(Directory(at(name)).existsSync(), isFalse);
      expect(
        resolveConfigFolder(p.context, base.path, name: name, legacy: legacy),
        at(legacy),
        reason: 'the licence and the engine stay where the app finds them',
      );
    } finally {
      open.closeSync();
    }
    // Next start, nothing holds it any more.
    expect(
      migrateConfigFolder(p.context, base.path, name: name, legacy: legacy),
      isTrue,
    );
    expect(File(p.join(at(name), 'licence.json')).existsSync(), isTrue);
  }, skip: Platform.isWindows ? false : 'only Windows refuses to rename it');

  test('Windows and Linux hosts use the new names', () {
    // Each host joins with its own separator, whatever machine runs the test.
    expect(
      const WindowsHost().configDirectory({'APPDATA': base.path}),
      p.windows.join(base.path, 'XEasy Studio'),
    );
    final home = base.path;
    expect(
      const LinuxHost().configDirectory({'XDG_CONFIG_HOME': home}),
      p.posix.join(home, 'xeasy-studio'),
    );
  });
}
