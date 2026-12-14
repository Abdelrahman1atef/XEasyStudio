import 'dart:ui' show Size;

import 'package:flutter/widgets.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/devices/developer_mode_hint.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';

import 'app_test.dart' show pumpStudio, go, settle;

ConnectedDevice _phone(String? os) => ConnectedDevice(
  udid: 'u',
  name: 'iPhone',
  connection: 'usb',
  osVersion: os,
);

void main() {
  test(
    'the hint is for iOS 16 and later, and for unknown versions or no phone',
    () {
      expect(needsDeveloperModeHint(null), isTrue, reason: 'not listed yet');
      expect(
        needsDeveloperModeHint(const []),
        isTrue,
        reason: 'no phone: unknown',
      );
      expect(needsDeveloperModeHint([_phone('16.7.16')]), isTrue);
      expect(needsDeveloperModeHint([_phone('17.5')]), isTrue);
      expect(
        needsDeveloperModeHint([_phone(null)]),
        isTrue,
        reason: 'unknown version',
      );
      expect(needsDeveloperModeHint([_phone('15.8.2')]), isFalse);
      expect(
        needsDeveloperModeHint([_phone('15.8.2'), _phone('17.0')]),
        isTrue,
      );
    },
  );

  test(
    'the strings say where the switch is and what to do when it is missing',
    () {
      expect(
        developerModeHint,
        contains('Settings â†’ Privacy & Security â†’ Developer Mode'),
      );
      expect(developerModeHint, contains('restart the iPhone'));
      expect(developerModeMissingSwitch, contains('tap Trust'));
      expect(
        developerModeMissingSwitch,
        contains('try installing an app once'),
      );
    },
  );

  testWidgets('Build & Run shows the hint next to an iOS 16 iPhone', (
    tester,
  ) async {
    await pumpStudio(tester);
    await go(tester, 'Build & Run');
    expect(find.text('Developer Mode'), findsOneWidget);
    expect(find.text(developerModeHint), findsOneWidget);
    expect(find.text(developerModeMissingSwitch), findsOneWidget);
  });

  testWidgets("the requirements list's iPhone row shows the same hint", (
    tester,
  ) async {
    await pumpStudio(tester, size: const Size(1500, 3600));
    await go(tester, 'Overview');
    await tester.tap(find.text('Requirements').first);
    await settle(tester, 4);
    expect(find.text(developerModeHint), findsWidgets);
    expect(find.text(developerModeMissingSwitch), findsWidgets);
    expect(find.byKey(const ValueKey('requirement-iphone')), findsOneWidget);
  });
}
