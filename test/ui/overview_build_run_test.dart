// ready, instead of only opening the page.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import 'app_test.dart' show check, go, pumpStudio, settle;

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

final _allGood = [
  check('Flutter project', 'Flutter SDK', 'success', 'Found'),
  check('iOS toolchain', 'swift', 'success', 'Found'),
  check('iOS toolchain', 'clang++', 'success', 'Found'),
  check('iOS toolchain', 'Darwin SDK', 'success', 'Installed'),
  check('iOS toolchain', 'AOT compiler (release)', 'success', 'Ready'),
  check('Deployment', 'Authentication', 'success', 'Credentials are valid.'),
  check('Deployment', 'Device service', 'success', 'Reachable'),
];

void main() {
  late Directory project;
  setUp(() {
    project = Directory.systemTemp.createTempSync('studio-overview-run-');
    File('${project.path}/pubspec.yaml').writeAsStringSync('name: demo\n');
    Directory('${project.path}/ios').createSync();
  });
  tearDown(() => project.deleteSync(recursive: true));

  testWidgets('with everything ready, Overview â†’ Build & Run starts the run', (
    tester,
  ) async {
    final studio = await pumpStudio(
      tester,
      doctor: _allGood,
      authStatus: _teamKeyStatus,
      settings: Settings()..projectPath = project.path,
      size: const Size(1500, 3000),
    );
    await go(tester, 'Overview');
    expect(studio.commands.where((c) => c.startsWith('flutter run')), isEmpty);
    await tester.tap(find.text('Build & Run').last);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(tester, 8);
    final runs = studio.commands
        .where((c) => c.startsWith('flutter run'))
        .toList();
    expect(runs, hasLength(1), reason: 'the run started by itself, once');
    expect(runs.single, contains('--udid 00008020-001A2B3C4D5E6F70'));
    expect(
      studio.services.app.buildRunRequested,
      isFalse,
      reason: 'the request is consumed',
    );
    expect(
      find.text('Options'),
      findsWidgets,
      reason: 'and the Build & Run page is showing',
    );
  });

  testWidgets(
    'with something missing, it only opens the page and the page says why',
    (tester) async {
      // The CLI says no team key is saved: signing is not ready.
      final studio = await pumpStudio(
        tester,
        doctor: _allGood,
        authStatus: jsonEncode({
          'v': 1,
          'type': 'auth_status',
          'deviceBuilds': null,
          'appStoreBuilds': null,
          'appleId': null,
          'apiKey': null,
        }),
        settings: Settings()..projectPath = project.path,
        size: const Size(1500, 3000),
      );
      await go(tester, 'Overview');
      await tester.tap(find.text('Build & Run').last);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await settle(tester, 8);
      expect(
        studio.commands.where((c) => c.startsWith('flutter run')),
        isEmpty,
      );
      expect(studio.services.app.buildRunRequested, isFalse);
      expect(find.text('Options'), findsWidgets);
      expect(
        find.byTooltip(
          'Sign in with an App Store Connect team key first (Signing).',
        ),
        findsWidgets,
      );
    },
  );
}
