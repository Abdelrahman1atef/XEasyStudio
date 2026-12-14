// The header's Standard / Smooth mirror switch: what it shows, what each choice
// says, and that the driver changes only after the user agrees.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/devices/phone_mode_switch.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

void main() {
  late FakeLauncher launcher;
  late StudioServices services;

  setUp(() {
    launcher = FakeLauncher();
    final settings = Settings()
      ..skipRequirementsAtLaunch = true
      ..udid = 'PHONE1';
    services = StudioServices(
      host: HostPlatform.current(),
      launcher: launcher,
      settings: settings,
      jobs: JobCenter(
        launcher: launcher,
        invocation: () => const XcrossInvocation.binary(),
      ),
    );
  });

  Widget app() => MaterialApp(
    theme: xDarkTheme(),
    home: Services(
      services: services,
      child: const Scaffold(body: Center(child: PhoneModeSwitch())),
    ),
  );

  void phone({String os = '16.7.16'}) => services.devices.devices = [
    ConnectedDevice(
      udid: 'PHONE1',
      name: 'iPhone',
      connection: 'usb',
      osVersion: os,
    ),
  ];

  // The driver is a Windows thing: the switch is not drawn elsewhere.
  final notWindows = !Platform.isWindows;

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('phone-mode-switch')));
    await tester.pumpAndSettle();
  }

  Future<void> letEngineExit(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (final p in launcher.processes) {
        await p.exit(0);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('AC-048-M1 no iPhone: the switch says so and does not open', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    expect(find.text('No iPhone'), findsOneWidget);
    await openMenu(tester);
    expect(find.text(smoothModeName), findsNothing, reason: 'no menu');
  }, skip: notWindows);

  testWidgets(
    'AC-048-M2 Apple driver: "Standard"; the menu names both modes and what each means',
    (tester) async {
      phone();
      await tester.pumpWidget(app());
      expect(find.text(standardModeName), findsOneWidget);
      await openMenu(tester);
      expect(find.text(standardModeName), findsWidgets);
      expect(find.text(smoothModeName), findsOneWidget);
      expect(find.textContaining('Build & Run, install, logs'), findsOneWidget);
      expect(find.textContaining('up to 60 fps'), findsOneWidget);
      expect(
        find.textContaining('unplugged and plugged in again'),
        findsOneWidget,
        reason: 'the replug is said before it is chosen',
      );
    },
    skip: notWindows,
  );

  testWidgets(
    'AC-048-M3 an iPhone on the screen driver shows "Smooth mirror"',
    (tester) async {
      services.deviceScreen.smoothDevices = {'PHONE1'};
      await tester.pumpWidget(app());
      expect(find.text(smoothModeName), findsOneWidget);
    },
    skip: notWindows,
  );

  testWidgets(
    'AC-048-M4 iOS 27: Smooth mirror is not offered, and the menu says why',
    (tester) async {
      phone(os: '27.2.1');
      await tester.pumpWidget(app());
      await openMenu(tester);
      expect(
        find.textContaining('Not needed: iPhones with iOS 27'),
        findsOneWidget,
      );
      await tester.tap(find.text(smoothModeName));
      await tester.pumpAndSettle();
      expect(find.textContaining('Switch this iPhone to'), findsNothing);
      expect(launcher.starts, isEmpty, reason: 'nothing was started');
    },
    skip: notWindows,
  );

  testWidgets(
    'AC-048-M5 choosing Smooth mirror asks first and switches only after "Switch"',
    (tester) async {
      phone();
      await tester.pumpWidget(app());
      await openMenu(tester);
      await tester.tap(find.text(smoothModeName));
      await tester.pumpAndSettle();
      expect(
        find.text('Switch this iPhone to $smoothModeName?'),
        findsOneWidget,
      );
      expect(launcher.starts, isEmpty, reason: 'not before the user agrees');

      // Saying no changes nothing.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(launcher.starts, isEmpty);

      await openMenu(tester);
      await tester.tap(find.text(smoothModeName));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Switch to $smoothModeName'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(
        launcher.starts.single.arguments,
        containsAllInOrder(['screen', 'driver', 'enable']),
      );
      await letEngineExit(tester);
    },
    skip: notWindows,
  );

  testWidgets(
    'AC-048-M6 choosing Standard says the cable must be replugged, then gives the Apple driver back',
    (tester) async {
      services.deviceScreen.smoothDevices = {'PHONE1'};
      await tester.pumpWidget(app());
      await openMenu(tester);
      await tester.tap(find.text(standardModeName));
      await tester.pumpAndSettle();
      expect(
        find.text('Switch this iPhone back to $standardModeName?'),
        findsOneWidget,
      );
      expect(find.textContaining('plug it in again'), findsOneWidget);
      await tester.tap(find.text('Switch to $standardModeName'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(
        launcher.starts.single.arguments,
        containsAllInOrder(['screen', 'driver', 'restore']),
      );
      await letEngineExit(tester);
    },
    skip: notWindows,
  );
}
