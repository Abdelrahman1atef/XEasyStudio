import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/package.dart';

void main() {
  group('AC-RB-3 the packaging script takes the product name once', () {
    test("defaults to the owner's name, XEasy Studio", () {
      expect(productNameFrom(const [], const {}), 'XEasy Studio');
    });

    test('reads PRODUCT_NAME from the environment', () {
      expect(
        productNameFrom(const [], const {'PRODUCT_NAME': 'XEasy Beta'}),
        'XEasy Beta',
      );
    });

    test('--product-name wins over the environment and ignores blanks', () {
      expect(
        productNameFrom(
          const ['--product-name=Faluka'],
          const {'PRODUCT_NAME': 'XEasy Beta'},
        ),
        'Faluka',
      );
      expect(
        productNameFrom(
          const ['--product-name= '],
          const {'PRODUCT_NAME': 'XEasy Beta'},
        ),
        'XEasy Beta',
      );
    });

    test('the Windows exe is named after the product', () {
      expect(windowsExeName('XEasy Studio'), 'XEasy Studio.exe');
      expect(windowsExeName('A/B: C?'), 'AB C.exe');
      expect(windowsExeName(' :? '), 'XEasy Studio.exe');
      expect(windowsBuiltExe, 'xeasy_studio.exe');
      expect(
        File('windows/CMakeLists.txt').readAsStringSync(),
        contains('set(BINARY_NAME "xeasy_studio")'),
        reason: 'the package renames the exe Flutter builds',
      );
    });

    test('the desktop entry carries the product name', () {
      final out = desktopEntry('XEasy Beta', exec: 'xeasy-studio');
      expect(out, startsWith('[Desktop Entry]\n'));
      expect(out, contains('\nName=XEasy Beta\n'));
      expect(out, contains('\nExec=xeasy-studio\n'));
    });
  });

  group('Linux .deb installs like a native app', () {
    test('the app id matches the runner, so the window gets its icon', () {
      expect(
        File('linux/CMakeLists.txt').readAsStringSync(),
        contains('set(APPLICATION_ID "$linuxAppId")'),
        reason: 'desktops match the window to <APPLICATION_ID>.desktop',
      );
      final entry = desktopEntry('XEasy Studio', exec: debianPackage);
      expect(entry, contains('\nIcon=$linuxAppId\n'));
      expect(entry, contains('\nStartupWMClass=$linuxAppId\n'));
      expect(entry, contains('\nCategories=Development;IDE;\n'));
      expect(entry, contains('\nTerminal=false\n'));
    });

    test('the icon files the package installs exist', () {
      expect(File('assets/brand/app-icon.png').existsSync(), isTrue);
      expect(File('assets/brand/app-icon.svg').existsSync(), isTrue);
      expect(
        File('linux/runner/my_application.cc').readAsStringSync(),
        contains('"app-icon.png"'),
        reason: 'a folder started without installing loads the bundled icon',
      );
    });

    test('the control file: name, size, dependencies and the old package', () {
      final control = debianControl(
        version: '1.2.0',
        installedKiB: 51234,
        productName: 'XEasy Studio',
      );
      final fields = {
        for (final line in control.split('\n').where((l) => l.contains(': ')))
          if (!line.startsWith(' '))
            line.substring(0, line.indexOf(': ')): line.substring(
              line.indexOf(': ') + 2,
            ),
      };
      expect(fields['Package'], 'xeasy-studio');
      expect(fields['Version'], '1.2.0');
      expect(fields['Architecture'], 'amd64');
      expect(fields['Installed-Size'], '51234');
      expect(fields['Depends'], contains('usbmuxd'));
      expect(fields['Depends'], contains('libgtk-3-0'));
      expect(fields['Conflicts'], oldDebianPackage);
      expect(fields['Replaces'], oldDebianPackage);
      expect(control, endsWith('\n'));
      expect(control, isNot(contains('\n\n')), reason: 'one stanza only');
    });

    test('Debian versions: releases as given, pre-releases sort first', () {
      expect(debianVersion('1.0.1'), '1.0.1');
      expect(debianVersion('1.2.0-beta.1'), '1.2.0~beta.1');
      expect(debianVersion('v1.0'), isNull);
      expect(debianVersion(''), isNull);
    });
  });

  group(
    'item 5: release builds carry the licence defines and honest package text',
    () {
      final now = DateTime.utc(2026, 11, 9, 23, 30);

      test(
        'BUILD_DATE is always passed: today in UTC, or a valid --build-date',
        () {
          expect(
            licenceDefines(const [], const {}, now),
            contains('--dart-define=BUILD_DATE=2026-11-09'),
          );
          expect(
            licenceDefines(const ['--build-date=2026-12-01'], const {}, now),
            contains('--dart-define=BUILD_DATE=2026-12-01'),
          );
          expect(
            licenceDefines(const ['--build-date=garbage'], const {}, now),
            contains('--dart-define=BUILD_DATE=2026-11-09'),
            reason: 'a bad date never silently drops the fallback date',
          );
        },
      );

      test(
        'LICENCE_URL and LICENCE_BUY_URL come from flags or the environment',
        () {
          final out = licenceDefines(
            const ['--buy-url=https://shop.example/buy/'],
            const {'LICENCE_URL': 'https://licence.example'},
            now,
          );
          expect(
            out,
            contains('--dart-define=LICENCE_URL=https://licence.example'),
          );
          expect(
            out,
            contains('--dart-define=LICENCE_BUY_URL=https://shop.example/buy/'),
          );
          final flagWins = licenceDefines(
            const ['--licence-url=https://a.example'],
            const {'LICENCE_URL': 'https://b.example'},
            now,
          );
          expect(
            flagWins,
            contains('--dart-define=LICENCE_URL=https://a.example'),
          );
        },
      );

      test('a missing or insecure service URL is left out with a warning', () {
        final warnings = <String>[];
        final out = licenceDefines(
          const [],
          const {'LICENCE_URL': 'http://licence.example'},
          now,
          warnings: warnings,
        );
        expect(out.any((d) => d.contains('LICENCE_URL')), isFalse);
        expect(out.any((d) => d.contains('LICENCE_BUY_URL')), isFalse);
        expect(warnings.join('\n'), contains('not an https URL'));
        expect(warnings.join('\n'), contains('LICENCE_BUY_URL is not set'));
        expect(
          licenceDefines(const [], const {
            'LICENCE_URL': 'http://localhost:8090',
          }, now),
          contains('--dart-define=LICENCE_URL=http://localhost:8090'),
          reason: 'http to this machine is allowed for local testing',
        );
      });

      test('NOTICE and the Debian text do not call the product free software or name contributors', () {
        final notice = noticeText('XEasy Studio');
        expect(notice, contains('commercial product'));
        expect(notice, contains('xcross command-line engine'));
        expect(notice, contains('AGPL-3.0'));
        expect(notice, contains('does not include the engine'));
        expect(notice, isNot(contains('bundles')));
        expect(notice, isNot(contains('XEasy Studio is free software')));
        expect(notice, isNot(contains('contributors')));
        expect(
          debianDescription().toLowerCase(),
          isNot(contains('without a mac')),
        );
        expect(debianDescription(), isNot(contains('contributors')));
      });

      test('the installer and desktop entry say neither "contributors" nor "without a Mac"', () {
        final texts = {
          'installer/windows/xcross-studio.iss': File(
            'installer/windows/xcross-studio.iss',
          ).readAsStringSync(),
          'desktop entry': desktopEntry('XEasy Studio', exec: debianPackage),
        };
        for (final MapEntry(key: path, value: text) in texts.entries) {
          expect(text, isNot(contains('contributors')), reason: path);
          expect(
            text.toLowerCase(),
            isNot(contains('without a mac')),
            reason: path,
          );
          expect(
            text,
            isNot(contains(r'LicenseFile={#Root}\LICENSE')),
            reason: '$path must not present the AGPL as the app licence',
          );
        }
      });
    },
  );
}
