import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/product.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/toolchain/toolchain_lock.dart';
// writes that never revert another window (B3).

void main() {
  final lock = ToolchainLock.current;

  test('the lock holds every tool of the pinned set', () {
    expect(lock.pins.keys, {
      'xcross',
      'vs',
      'flutter',
      'swift',
      'llvm',
      'darwinSdk',
      'python',
      'pymobiledevice3',
      'git',
      'appleMobileDevice',
    });
    expect(lock.versionOf('flutter'), '3.47.0');
    expect(lock.pin('flutter')!.engine, isNotEmpty);
    expect(lock.pin('appleMobileDevice')!.detectOnly, isTrue);
    // The fork has no real version yet: it is pending, never invented.
    expect(lock.pin('xcross')!.version, isNull);
    expect(() => lock.versionOf('xcross'), throwsStateError);
  });

  test('AC-038-1 no pinned version is written anywhere else in lib/', () {
    final versions = [
      for (final pin in lock.pins.values)
        if (pin.version != null) pin.version!,
    ];
    final hits = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('toolchain_lock.dart')) continue;
      final text = entity.readAsStringSync();
      for (final version in versions) {
        if (RegExp('(?<![0-9.])${RegExp.escape(version)}(?![0-9])')
            .hasMatch(text)) {
          hits.add('${entity.path}: $version');
        }
      }
    }
    expect(hits, isEmpty);
  });

  group('AC-038-2 installed against pinned', () {
    ToolPin pin(String id) => lock.pin(id)!;

    test('an exact match is OK; the output text is parsed', () {
      expect(
        compareToPin(pin('python'), 'Python 3.14.0').match,
        VersionMatch.ok,
      );
      expect(compareToPin(pin('swift'), 'v6.4.2').match, VersionMatch.ok);
      expect(
        compareToPin(pin('pymobiledevice3'), 'Version: 11.49.1').match,
        VersionMatch.ok,
      );
    });

    test('another version says what was found and what XEasyStudio uses', () {
      final check = compareToPin(pin('llvm'), 'clang version 22.1.0');
      expect(check.match, VersionMatch.different);
      expect(
        check.differentText,
        'Different version: found 22.1.0, $productName uses 23.1.4',
      );
    });

    test('nothing installed is Missing; an unreadable answer too', () {
      expect(compareToPin(pin('python'), null).match, VersionMatch.missing);
      expect(
        compareToPin(pin('python'), 'command not found').match,
        VersionMatch.missing,
      );
    });

    test('a tool with no pin yet is Pending; the driver is only detected', () {
      expect(
        compareToPin(pin('xcross'), 'xcross 2.0.9').match,
        VersionMatch.pending,
      );
      expect(
        compareToPin(pin('appleMobileDevice'), 'running').match,
        VersionMatch.detectOnly,
      );
      expect(
        compareToPin(pin('appleMobileDevice'), null).match,
        VersionMatch.missing,
      );
    });

    test('the fork build version "2.1.0-xs.1" is read whole', () {
      expect(versionIn('xcross 2.1.0-xs.1'), '2.1.0-xs.1');
    });
  });

  test(
    'AC-038-3 Flutter installs are exact versions, never auto or latest',
    () {
      final pinned = lock.versionOf('flutter');
      expect(XcrossCommands.flutterSdkInstall(pinned), [
        'flutter',
        'sdk',
        'install',
        '3.47.0',
      ]);
      expect(XcrossCommands.flutterSdkUse(pinned), [
        'flutter',
        'sdk',
        'use',
        '3.47.0',
      ]);
      for (final bad in ['auto', 'latest', 'stable', '3.47', '']) {
        expect(
          () => XcrossCommands.flutterSdkInstall(bad),
          throwsArgumentError,
        );
      }
    },
  );

  group('B3 settings writes keep another window\'s change', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('settings_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'window A changing the theme does not undo window B\'s engine path',
      () async {
        final a = await Settings.load(dir.path);
        await a.update((s) => s.theme = ThemePreference.light);
        final b = await Settings.load(dir.path);
        await b.update((s) => s.projectPath = '/work/app');
        // A still holds the old project path in memory and changes another key.
        await a.update((s) => s.consoleOpen = false);
        final file = jsonDecode(
          File(p.join(dir.path, 'settings.json')).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(file['projectPath'], '/work/app');
        expect(file['theme'], 'light');
        expect(file['consoleOpen'], false);
      },
    );

    test('a first write with no file saves everything', () async {
      final s = await Settings.load(dir.path);
      await s.update((s) => s.udid = 'ABC');
      final file = jsonDecode(
        File(p.join(dir.path, 'settings.json')).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(file['udid'], 'ABC');
      expect(file.containsKey('invocation'), isTrue);
    });
  });
}
