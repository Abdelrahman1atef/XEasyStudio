// Feature 048: the Device screen panel (frame, messages, live picture).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/devices/device_screen_panel.dart';
import 'package:xeasy_studio/features/devices/iphone_frames.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/device_screen.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

String _event(Map<String, Object?> e) => jsonEncode({'v': 1, ...e});

void main() {
  late FakeLauncher launcher;
  late StudioServices services;

  setUp(() {
    launcher = FakeLauncher();
    final settings = Settings()
      ..skipRequirementsAtLaunch = true
      ..udid = 'PHONE1';
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    services = StudioServices(
      host: HostPlatform.current(),
      launcher: launcher,
      settings: settings,
      jobs: jobs,
    );
  });

  Widget app() => MaterialApp(
    theme: xDarkTheme(),
    home: Services(
      services: services,
      child: Scaffold(
        body: SizedBox(
          width: 420,
          height: 820,
          child: DeviceScreenPanel(
            viewBuilder: (context, url) => Container(
              key: const Key('live-view'),
              color: Colors.blue,
              child: Text(url),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  /// Closes the panel, runs out the graceful-stop timer and lets every fake
  /// engine process exit, so nothing is left pending.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      for (final p in launcher.processes) {
        await p.exit(0);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets(
    'AC-048-U1 opening the panel starts the stream and shows "Connecting"',
    (tester) async {
      await tester.pumpWidget(app());
      await flush(tester);
      expect(
        launcher.starts.single.arguments,
        containsAllInOrder(['screen', 'stream', '--udid', 'PHONE1']),
      );
      expect(find.text('Connecting to the iPhone…'), findsOneWidget);
      expect(find.text('The picture stays on this PC.'), findsOneWidget);
      await finish(tester);
    },
  );

  testWidgets('AC-048-U2 live: the picture, the model and the status line', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester);
    launcher.processes.single
      ..out(_event({'type': 'screen_device', 'productType': 'iPhone10,6'}))
      ..out(
        _event({
          'type': 'screen_ready',
          'url': 'http://127.0.0.1:5/t/stream.h264',
          'viewer': 'http://127.0.0.1:5/t/viewer',
          'codec': 'h264',
          'width': 1126,
          'height': 2436,
          'method': 'quicktime',
          'touch': false,
        }),
      )
      ..out(_event({'type': 'screen_stats', 'fps': 59.6, 'mbps': 10.7}));
    await flush(tester);
    expect(find.byKey(const Key('live-view')), findsOneWidget);
    expect(find.text('http://127.0.0.1:5/t/viewer'), findsOneWidget);
    expect(find.text('iPhone X'), findsOneWidget);
    expect(find.text('Live · 60 fps · Smooth · Picture only'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('AC-048-U3 Smooth mode needed: one clear message', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester);
    final p = launcher.processes.single
      ..out(
        _event({
          'type': 'screen_end',
          'reason': 'driver_needed',
          'message': 'libusb0.dll is not installed',
        }),
      );
    await flush(tester);
    await tester.runAsync(() => p.exit(1));
    await flush(tester);
    expect(find.text('This iPhone is not in Smooth mirror'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('AC-048-U4 closing the panel stops the stream gracefully', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester);
    final p = launcher.processes.single;
    await tester.pumpWidget(const SizedBox());
    await flush(tester);
    expect(p.stdinLines, [screenStopWord]);
    await finish(tester);
  });

  test('AC-048-U5 frames follow the model; unknown models are guessed from the picture', () {
    expect(frameFor('iPhone10,6').cut, IphoneCut.notch);
    expect(frameFor('iPhone15,2').cut, IphoneCut.island);
    expect(frameFor('iPhone14,6').homeButton, isTrue);
    expect(frameFor('iPhone99,9', aspect: 375 / 667).homeButton, isTrue);
    expect(frameFor('iPhone99,9', aspect: 393 / 852).cut, IphoneCut.island);
    final l = layoutIphone(
      frameFor('iPhone10,6'),
      const Size(375, 812),
      const Size(420, 700),
    );
    expect(l.frame.height, lessThanOrEqualTo(700 - 32 + 0.01));
    expect(l.screen.width / l.screen.height, closeTo(375 / 812, 0.001));
    expect(l.frame.contains(l.screen.center), isTrue);
  });

  testWidgets(
    'AC-048-U6 Smooth mode needed: the button opens the permission screen first',
    (tester) async {
      await tester.pumpWidget(app());
      await flush(tester);
      final p = launcher.processes.single
        ..out(
          _event({
            'type': 'screen_end',
            'reason': 'driver_needed',
            'message': 'libusb0.dll is not installed',
          }),
        );
      await flush(tester);
      await tester.runAsync(() => p.exit(1));
      await flush(tester);
      await tester.tap(find.text('Switch to Smooth mirror').first);
      await tester.pumpAndSettle();
      expect(find.text('Switch this iPhone to Smooth mirror?'), findsOneWidget);
      expect(
        find.textContaining('administrator permission once'),
        findsOneWidget,
      );
      final startsBefore = launcher.starts.length;
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        launcher.starts.length,
        startsBefore,
        reason: 'cancel changes nothing',
      );
      await finish(tester);
    },
  );

  testWidgets(
    'AC-048-U7 the classic dock shows the panel beside the page and closes',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: xDarkTheme(),
          home: Services(
            services: services,
            child: const Scaffold(
              body: SizedBox(
                width: 1200,
                height: 800,
                child: DeviceScreenDock(child: Text('PAGE')),
              ),
            ),
          ),
        ),
      );
      expect(find.text('PAGE'), findsOneWidget);
      expect(find.byType(DeviceScreenPanel), findsNothing);
      services.deviceScreen.panelOpen.value = true;
      await tester.pump();
      expect(find.byType(DeviceScreenPanel), findsOneWidget);
      expect(
        find.text('PAGE'),
        findsOneWidget,
        reason: 'the page stays beside it',
      );
      await tester.tap(find.byTooltip('Hide the Device screen'));
      await tester.pump();
      expect(services.deviceScreen.panelOpen.value, isFalse);
      await finish(tester);
    },
  );

  testWidgets('AC-048-U8 touch on: the header says so and shows Home', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await flush(tester);
    final p = launcher.processes.single
      ..out(
        _event({
          'type': 'screen_ready',
          'url': 'http://127.0.0.1:5/t/stream.h264',
          'viewer': 'http://127.0.0.1:5/t/viewer',
          'codec': 'h264',
          'width': 1126,
          'height': 2436,
          'method': 'quicktime',
          'touch': false,
        }),
      )
      ..out(_event({'type': 'screen_touch', 'state': 'starting'}));
    await flush(tester);
    expect(find.textContaining('Starting touch'), findsOneWidget);
    expect(find.byTooltip('Home'), findsNothing);

    p.out(_event({'type': 'screen_touch', 'available': true, 'fast': true}));
    await flush(tester);
    expect(find.textContaining('Touch on (fast)'), findsOneWidget);
    expect(find.byTooltip('Home'), findsOneWidget);

    p.out(
      _event({
        'type': 'screen_touch',
        'available': false,
        'reason': 'not_installed',
        'message': 'The touch helper is not on this iPhone yet.',
      }),
    );
    await flush(tester);
    expect(find.textContaining('touch not set up'), findsOneWidget);
    expect(find.byTooltip('Home'), findsNothing);
    await finish(tester);
  });

  Map<String, Object?> readyEvent() => {
    'type': 'screen_ready',
    'url': 'http://127.0.0.1:5/t/stream.h264',
    'viewer': 'http://127.0.0.1:5/t/viewer',
    'codec': 'h264',
    'width': 1126,
    'height': 2436,
    'method': 'quicktime',
    'touch': false,
  };

  testWidgets(
    'AC-048-U9 touch helper missing: a hint with Install, which asks first, installs, then restarts the screen',
    (tester) async {
      await tester.pumpWidget(app());
      await flush(tester);
      launcher.processes.single
        ..out(_event(readyEvent()))
        ..out(
          _event({
            'type': 'screen_touch',
            'available': false,
            'reason': 'not_installed',
            'message': 'The touch helper is not on this iPhone yet.',
          }),
        );
      await flush(tester);
      expect(
        find.text('Touch needs the touch helper on the iPhone'),
        findsOneWidget,
      );
      await tester.tap(find.text('Install touch helper'));
      await tester.pumpAndSettle();
      expect(
        find.text('Install the touch helper on this iPhone?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Install'));
      await flush(tester);
      final setup = launcher.processes.last;
      expect(
        launcher.starts.last.arguments,
        containsAllInOrder(['screen', 'touch-setup', '--udid', 'PHONE1']),
      );
      setup.out(
        _event({
          'type': 'touch_setup',
          'step': 'sign',
          'detail': 'Signing it with your Apple account',
        }),
      );
      await flush(tester);
      expect(find.text('Installing the touch helper…'), findsOneWidget);
      expect(
        find.textContaining('Signing it with your Apple account'),
        findsWidgets,
      );

      final streams = launcher.starts
          .where((s) => s.arguments.contains('stream'))
          .length;
      setup.out(
        _event({
          'type': 'touch_setup_done',
          'ok': true,
          'bundleId': 'XCR-TEAM.com.xcross.touchhelper.xctrunner',
          'message': 'The touch helper is on the iPhone.',
        }),
      );
      await tester.runAsync(() => setup.exit(0));
      await flush(tester);
      await tester.runAsync(() async {
        await launcher.processes.first.exit(0);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await flush(tester);
      expect(
        launcher.starts.where((s) => s.arguments.contains('stream')).length,
        greaterThan(streams),
        reason: 'the screen starts again, so touch comes up',
      );
      await finish(tester);
    },
  );

  testWidgets(
    'AC-048-U10 touch helper not starting: what to check on the iPhone, Try again and Reinstall',
    (tester) async {
      await tester.pumpWidget(app());
      await flush(tester);
      launcher.processes.single
        ..out(_event(readyEvent()))
        ..out(
          _event({
            'type': 'screen_touch',
            'available': false,
            'reason': 'error',
            'message': 'The touch helper on the iPhone did not answer.',
          }),
        );
      await flush(tester);
      expect(find.text('The touch helper did not start'), findsOneWidget);
      expect(find.textContaining('Developer Mode is on'), findsOneWidget);
      expect(find.textContaining('VPN & Device Management'), findsOneWidget);
      expect(
        find.textContaining('No need to open the touch helper'),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Reinstall'), findsOneWidget);
      await finish(tester);
    },
  );
}
