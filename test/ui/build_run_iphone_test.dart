// Build & Run with the iPhone parts merged in (the Devices page): the
// installed apps a page at a time, and the .ipa to install following the
// project.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/state/settings.dart';

import 'app_test.dart' show go, pumpStudio, settle;

const _tall = Size(1500, 4000);

String _app(int i) {
  final n = i.toString().padLeft(2, '0');
  return jsonEncode({
    'v': 1,
    'type': 'app',
    'bundleId': 'com.example.app$n',
    'name': 'App $n',
    'version': '1.$i',
  });
}

String _range(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('apps-range'))).data!;

final _teamKeyStatus = jsonEncode({
  'v': 1,
  'type': 'auth_status',
  'deviceBuilds': 'api-key',
  'appStoreBuilds': 'api-key',
  'appleId': null,
  'apiKey': {
    'keyType': 'team',
    'issuerId': 'issuer-uuid',
    'keyId': 'KEY123',
    'privateKeyPath': r'C:\keys\AuthKey_KEY123.p8',
    'privateKeyFound': true,
  },
});

void main() {
  group('buttons stop showing "running" when their job ends', () {
    testWidgets('Sign & install', (tester) async {
      final studio = await pumpStudio(
        tester,
        size: _tall,
        authStatus: _teamKeyStatus,
        settings: Settings()..lastIpa = r'C:\builds\demo.ipa',
      );
      await go(tester, 'Build & Run');
      await tester.tap(find.text('Sign & install'));
      await settle(tester, 6);
      expect(
        studio.commands.where(
          (c) => c.startsWith(r'install C:\builds\demo.ipa'),
        ),
        hasLength(1),
      );
      expect(find.text('Installing…'), findsNothing);
      expect(find.text('Sign & install'), findsOneWidget);
    });

    testWidgets('Build IPA', (tester) async {
      final project = Directory.systemTemp.createTempSync('studio-build-');
      addTearDown(() => project.deleteSync(recursive: true));
      File(p.join(project.path, 'pubspec.yaml'))
          .writeAsStringSync('name: demo\nversion: 1.0.0+1\n');
      Directory(p.join(project.path, 'ios')).createSync();
      final studio = await pumpStudio(
        tester,
        size: _tall,
        settings: Settings()..projectPath = project.path,
      );
      await go(tester, 'Build & Run');
      await settle(tester, 4);
      await tester.tap(find.text('Build IPA').last);
      await settle(tester, 8);
      expect(
        studio.commands.where((c) => c.startsWith('flutter build')),
        hasLength(1),
      );
      expect(find.text('Building…'), findsNothing);
    });
  });

  testWidgets('Build & Run has the iPhone, the build and the installed apps', (
    tester,
  ) async {
    await pumpStudio(tester, size: _tall);
    await go(tester, 'Build & Run');
    for (final text in [
      'Test Phone',
      'Options',
      'Install an app (.ipa)',
      'Installed apps',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
  });

  testWidgets('installed apps come a page at a time, with search', (
    tester,
  ) async {
    await pumpStudio(
      tester,
      size: _tall,
      extraScript: (process, arguments) {
        if (arguments.take(2).join(' ') == 'app list') {
          // Out of order: the list is sorted by name.
          for (var i = 23; i >= 1; i--) {
            process.out(_app(i));
          }
        }
      },
    );
    await go(tester, 'Build & Run');
    await tester.tap(find.text('Load apps'));
    await settle(tester, 6);
    expect(find.text('23 apps on the iPhone.'), findsOneWidget);
    expect(find.text('App 01'), findsOneWidget);
    expect(find.text('App 10'), findsOneWidget);
    expect(find.text('App 11'), findsNothing);
    expect(_range(tester), '1–10 of 23');

    await tester.tap(find.byKey(const ValueKey('apps-next')));
    await settle(tester, 8);
    expect(find.text('App 11'), findsOneWidget);
    expect(find.text('App 01'), findsNothing);
    expect(_range(tester), '11–20 of 23');

    await tester.tap(find.byKey(const ValueKey('apps-next')));
    await settle(tester, 8);
    expect(_range(tester), '21–23 of 23');
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('apps-next')))
          .onPressed,
      isNull,
      reason: 'the last page',
    );

    await tester.enterText(find.byKey(const ValueKey('apps-search')), 'app07');
    await settle(tester, 8);
    expect(find.text('App 07'), findsOneWidget);
    expect(find.text('App 21'), findsNothing);
    expect(
      find.byKey(const ValueKey('apps-range')),
      findsNothing,
      reason: 'one page',
    );

    await tester.enterText(find.byKey(const ValueKey('apps-search')), 'zzz');
    await settle(tester, 4);
    expect(find.text('No app matches "zzz".'), findsOneWidget);
  });

  group('the .ipa to install follows the project', () {
    late Directory built;
    late Directory empty;
    late String ipa;
    setUp(() {
      built = Directory.systemTemp.createTempSync('studio-built-');
      ipa = p.join(built.path, 'build', 'xcross-ios', 'ipa', 'demo.ipa');
      File(ipa)
        ..createSync(recursive: true)
        ..writeAsStringSync('ipa');
      empty = Directory.systemTemp.createTempSync('studio-empty-');
    });
    tearDown(() {
      built.deleteSync(recursive: true);
      empty.deleteSync(recursive: true);
    });

    testWidgets("it starts at the project's newest build", (tester) async {
      final settings = Settings()
        ..projectPath = built.path
        ..lastIpa = r'C:\elsewhere\old.ipa';
      await pumpStudio(tester, size: _tall, settings: settings);
      await go(tester, 'Build & Run');
      await settle(tester, 3);
      expect(settings.lastIpa, ipa);
      expect(find.text("This project's newest build."), findsOneWidget);

      // Another project with no build: the .ipa of the one before goes.
      await settings.update((s) => s.projectPath = empty.path);
      await settle(tester, 3);
      expect(settings.lastIpa, isNull);
    });

    testWidgets('an older pick offers the newest build', (tester) async {
      final older = p.join(built.path, 'build', 'xcross-ios', 'older.ipa');
      File(older).writeAsStringSync('older');
      final settings = Settings()
        ..projectPath = built.path
        ..lastIpa = older;
      await pumpStudio(tester, size: _tall, settings: settings);
      await go(tester, 'Build & Run');
      await settle(tester, 3);
      expect(settings.lastIpa, older, reason: 'a pick in this project stays');
      await tester.tap(find.byKey(const ValueKey('use-newest-ipa')));
      await settle(tester, 3);
      expect(settings.lastIpa, ipa);
    });
  });
}
