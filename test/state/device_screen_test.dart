// Feature 048: the live iPhone screen follows the panel and the phone.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';
import 'package:xeasy_studio/src/state/device_screen.dart';
import 'package:xeasy_studio/src/state/devices.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

class _Windows implements ScreenWindowHost {
  final opened = <String>[];
  final _closed = Completer<void>();
  bool closeAsked = false;

  void closeWindow() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> open(String udid) {
    opened.add(udid);
    return _closed.future;
  }

  @override
  Future<void> close() async {
    closeAsked = true;
    closeWindow();
  }
}

class _Devices extends DeviceController {
  _Devices(super.jobs, super.settings);

  void show(List<String> udids) {
    devices = [
      for (final id in udids)
        ConnectedDevice.fromJson({
          'udid': id,
          'name': 'iPhone',
          'osVersion': '16.7.16',
        }),
    ];
    notifyListeners();
  }
}

String _event(Map<String, Object?> e) => jsonEncode({'v': 1, ...e});

const _ready = {
  'type': 'screen_ready',
  'url': 'http://127.0.0.1:5/t/stream.h264',
  'viewer': 'http://127.0.0.1:5/t/viewer',
  'codec': 'h264',
  'width': 1126,
  'height': 2436,
  'method': 'quicktime',
  'touch': false,
};

void main() {
  late FakeLauncher launcher;
  late JobCenter jobs;
  late Settings settings;
  late _Devices devices;
  late DeviceScreenController screen;

  setUp(() {
    launcher = FakeLauncher();
    jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    settings = Settings()..udid = 'PHONE1';
    devices = _Devices(jobs, settings);
    screen = DeviceScreenController(
      jobs,
      devices,
      settings,
      retryDelay: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 200),
    );
  });

  tearDown(() => screen.dispose());

  test('AC-048-S20 another iPhone starts clean: no old model name, no old touch helper result', () async {
    screen.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    launcher.processes.single
      ..out(_event({'type': 'screen_device', 'productType': 'iPhone10,6'}))
      ..out(_event(_ready));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    screen.lastTouchSetup = const TouchSetupDone(
      ok: false,
      bundleId: null,
      step: 'install',
      message: 'usbmux has no device matching udid',
    );
    expect(screen.productType, 'iPhone10,6');

    await screen.stop();
    settings.udid = 'PHONE2';
    devices.show(['PHONE2']);
    screen.start();
    await Future<void>.delayed(Duration.zero);

    expect(screen.udid, 'PHONE2');
    expect(screen.productType, isNull);
    expect(screen.lastTouchSetup, isNull);
  });

  test('AC-048-S21 Home and the app switcher: JSON buttons on iOS 27; the app switcher is off on older iPhones', () async {
    for (final apple in [true, false]) {
      final posted = <Uri>[];
      final bodies = <String>[];
      final c = DeviceScreenController(
        jobs,
        devices,
        settings,
        retryDelay: const Duration(milliseconds: 20),
        stopGrace: const Duration(milliseconds: 200),
        post: (uri) async => posted.add(uri),
        postJson: (uri, body) async {
          posted.add(uri);
          bodies.add(body);
        },
      );
      addTearDown(c.dispose);
      c.setVisible(true);
      await Future<void>.delayed(Duration.zero);
      final p = launcher.processes.last
        ..out(
          _event({
            ..._ready,
            'viewer': 'http://127.0.0.1:5/t/viewer',
            'method': apple ? 'coredevice' : 'quicktime',
          }),
        )
        ..out(_event({'type': 'screen_touch', 'available': true}));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.touch, ScreenTouchStatus.on);

      await c.pressHome();
      if (apple) {
        expect(posted.single.toString(), 'http://127.0.0.1:5/t/button');
        expect(bodies.single, '{"name":"home"}');
      } else {
        expect(
          posted.single.toString(),
          'http://127.0.0.1:5/t/button?name=home',
        );
        expect(bodies, isEmpty);
      }

      posted.clear();
      bodies.clear();
      expect(c.canOpenAppSwitcher, apple, reason: 'only iOS 27 can');
      await c.openAppSwitcher();
      if (apple) {
        expect(posted.map((u) => u.path), ['/t/button', '/t/button']);
        expect(bodies, [
          '{"name":"home"}',
          '{"name":"home"}',
        ], reason: 'Home twice');
      } else {
        expect(posted, isEmpty, reason: 'nothing is sent where it cannot work');
        expect(bodies, isEmpty);
      }
      p.out(_event({'type': 'screen_end', 'reason': 'stopped', 'message': ''}));
      await c.stop();
    }
  });

  test('AC-048-S22 the mode is read from what is found: Standard (Apple lists it), Smooth mirror (screen driver), none; iOS 27 needs no switch', () {
    expect(screen.phoneMode, isNull, reason: 'no iPhone');

    devices.show(['PHONE1']);
    expect(screen.phoneMode, PhoneMode.standard);
    expect(screen.smoothMirrorApplies, isTrue, reason: 'iOS 16');

    screen.smoothDevices = {'PHONE1'};
    devices.show([]);
    expect(screen.phoneMode, PhoneMode.smooth);

    // iOS 27 and later: Apple's own screen service, no driver to switch.
    devices.devices = [
      ConnectedDevice.fromJson({
        'udid': 'PHONE1',
        'name': 'iPhone',
        'osVersion': '27.2.1',
      }),
    ];
    screen.smoothDevices = {};
    expect(screen.phoneMode, PhoneMode.standard);
    expect(screen.smoothMirrorApplies, isFalse);
  });

  test('AC-048-S1 the engine events parse and the command line is right', () {
    expect(XcrossCommands.screenStream('PHONE1'), [
      'screen',
      'stream',
      '--udid',
      'PHONE1',
      '--json',
    ]);
    final ready = XcrossEvent.tryParse(_event(_ready))! as ScreenReady;
    expect(ready.viewer, 'http://127.0.0.1:5/t/viewer');
    expect(ready.width, 1126);
    final stats =
        XcrossEvent.tryParse(
              _event({'type': 'screen_stats', 'fps': 59.8, 'mbps': 10.7}),
            )!
            as ScreenStats;
    expect(stats.fps, 59.8);
    final end =
        XcrossEvent.tryParse(
              _event({
                'type': 'screen_end',
                'reason': 'unplugged',
                'message': '',
              }),
            )!
            as ScreenEnd;
    expect(end.reason, 'unplugged');
  });

  test('AC-048-S2 showing the panel starts the stream and goes live', () async {
    screen.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    expect(
      launcher.starts.single.arguments,
      containsAllInOrder(['screen', 'stream', '--udid', 'PHONE1', '--json']),
    );
    expect(screen.phase, ScreenPhase.starting);
    expect(jobs.jobs, isEmpty, reason: 'not a console job');

    final p = launcher.processes.single
      ..out(
        _event({
          'type': 'screen_preparing',
          'step': 'connecting',
          'detail': 'Opening the device',
        }),
      );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(screen.phase, ScreenPhase.preparing);
    expect(screen.preparing, 'Opening the device');

    p
      ..out(_event({'type': 'screen_device', 'productType': 'iPhone10,6'}))
      ..out(_event(_ready))
      ..out(_event({'type': 'screen_stats', 'fps': 59.8, 'mbps': 10.7}));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(screen.phase, ScreenPhase.live);
    expect(screen.ready!.viewer, 'http://127.0.0.1:5/t/viewer');
    expect(screen.productType, 'iPhone10,6');
    expect(screen.fps, 59.8);
  });

  test(
    'AC-048-S3 hiding the panel stops gracefully (stop word first, no kill)',
    () async {
      screen.setVisible(true);
      await Future<void>.delayed(Duration.zero);
      final p = launcher.processes.single;
      screen.setVisible(false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(p.stdinLines, [screenStopWord]);
      await p.exit(0);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(launcher.killed, isEmpty);
      expect(screen.phase, ScreenPhase.idle);
    },
  );

  test('AC-048-S3 a stream that ignores the stop word is killed after the grace time', () async {
    screen.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    screen.setVisible(false);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(launcher.killed, hasLength(1));
  });

  test(
    'AC-048-S4 an unexpected end while visible retries (unplug / replug)',
    () async {
      screen.setVisible(true);
      await Future<void>.delayed(Duration.zero);
      launcher.processes.single.out(
        _event({'type': 'screen_end', 'reason': 'unplugged', 'message': ''}),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await launcher.processes.single.exit(1);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(screen.phase, ScreenPhase.reconnecting);
      expect(screen.lastEnd!.reason, 'unplugged');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(launcher.starts, hasLength(2));
    },
  );

  test('AC-048-S5 an engine without the helper does not retry', () async {
    screen.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    launcher.processes.single.out(
      _event({
        'type': 'screen_end',
        'reason': 'helper_missing',
        'message': 'Update the engine.',
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await launcher.processes.single.exit(1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(screen.phase, ScreenPhase.ended);
    expect(launcher.starts, hasLength(1));
  });

  test(
    'AC-048-S6 a newly connected iPhone asks to open the panel (setting on)',
    () async {
      expect(screen.openRequests, 0);
      devices.show(['PHONE1']);
      expect(screen.openRequests, 1);
      devices.show(['PHONE1']);
      expect(screen.openRequests, 1, reason: 'same phone, no new request');
      await settings.update((s) => s.showScreenOnConnect = false);
      devices.show(['PHONE1', 'PHONE2']);
      expect(screen.openRequests, 1, reason: 'setting off');
    },
  );

  test('AC-048-S6 the setting is saved and defaults to on', () {
    expect(Settings().showScreenOnConnect, isTrue);
    final s = Settings()..showScreenOnConnect = false;
    expect(s.toJson()['showScreenOnConnect'], isFalse);
  });

  test('AC-048-S7 no chosen iPhone: nothing starts', () async {
    settings.udid = null;
    screen.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    expect(launcher.starts, isEmpty);
    expect(screen.phase, ScreenPhase.idle);
  });

  test('AC-048-S8 Smooth mode: the switch runs for the chosen iPhone and reports a replug', () async {
    final result = screen.enableSmoothMode();
    await Future<void>.delayed(Duration.zero);
    expect(screen.driverBusy, isTrue);
    expect(
      launcher.starts.single.arguments,
      containsAllInOrder([
        'screen',
        'driver',
        'enable',
        '--udid',
        'PHONE1',
        '--json',
      ]),
    );
    final p = launcher.processes.single
      ..out(
        _event({
          'type': 'screen_driver_change',
          'action': 'enable',
          'serial': 'PHONE1',
          'ok': true,
          'message': 'Unplug the cable and plug it in again.',
          'replug': true,
        }),
      );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await p.exit(0);
    final change = await result;
    expect(change!.ok, isTrue);
    expect(screen.lastDriverChange!.replug, isTrue);
    expect(screen.driverBusy, isFalse);
    expect(settings.smoothPhones, {'PHONE1'});
  });

  test(
    'AC-048-S9 a declined switch is reported and nothing restarts',
    () async {
      final result = screen.restoreAppleDriver();
      await Future<void>.delayed(Duration.zero);
      expect(
        launcher.starts.single.arguments,
        containsAllInOrder(['screen', 'driver', 'restore', '--udid', 'PHONE1']),
      );
      final p = launcher.processes.single
        ..out(
          _event({
            'type': 'screen_driver_change',
            'action': 'restore',
            'serial': 'PHONE1',
            'ok': false,
            'message': 'Windows permission was not given. Nothing was changed.',
          }),
        );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await p.exit(1);
      final change = await result;
      expect(change!.ok, isFalse);
      expect(screen.lastDriverChange!.message, contains('Windows permission'));
      expect(launcher.starts, hasLength(1));
    },
  );

  test('AC-048-S10 an iPhone in Smooth mode (not listed by Apple) is found, opens the panel and streams', () async {
    settings.udid = null;
    settings.smoothPhones = {'388855A5602B2D44E545EC8B4C5E45B95CC1EA47'};
    final polling = DeviceScreenController(
      jobs,
      devices,
      settings,
      retryDelay: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 200),
      smoothPoll: const Duration(hours: 1),
    );
    addTearDown(polling.dispose);
    polling.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    expect(
      launcher.starts.first.arguments,
      containsAllInOrder(['screen', 'devices', '--json']),
    );
    launcher.processes.first.out(
      _event({
        'type': 'screen_devices',
        'driver': 'libusb0',
        'devices': [
          {
            'serial': '388855A5602B2D44E545EC8B4C5E45B95CC1EA47',
            'configurations': 4,
            'captureReady': false,
          },
        ],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(polling.smoothDevices, {'388855A5602B2D44E545EC8B4C5E45B95CC1EA47'});
    expect(polling.openRequests, 1);
    expect(polling.targetUdid, '388855A5602B2D44E545EC8B4C5E45B95CC1EA47');
    expect(
      launcher.starts.last.arguments,
      containsAllInOrder([
        'screen',
        'stream',
        '--udid',
        '388855A5602B2D44E545EC8B4C5E45B95CC1EA47',
      ]),
    );
    await launcher.processes.first.exit(0);
  });

  test('AC-048-S13 an iPhone on the Smooth mode driver that was not chosen gets Apple'
      's driver back by itself, once', () async {
    settings.udid = null;
    settings.smoothPhones = {'CHOSEN1'};
    final polling = DeviceScreenController(
      jobs,
      devices,
      settings,
      retryDelay: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 200),
      smoothPoll: const Duration(hours: 1),
    );
    addTearDown(polling.dispose);
    await Future<void>.delayed(Duration.zero);
    launcher.processes.first.out(
      _event({
        'type': 'screen_devices',
        'driver': 'libusb0',
        'devices': [
          {'serial': 'CHOSEN1', 'configurations': 4, 'captureReady': false},
          {
            'serial': '00008130-0016056C22A2001C',
            'configurations': 4,
            'captureReady': false,
          },
        ],
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final restores = launcher.starts
        .where((s) => s.arguments.contains('driver'))
        .toList();
    expect(restores, hasLength(1));
    expect(
      restores.single.arguments,
      containsAllInOrder([
        'screen',
        'driver',
        'restore',
        '--udid',
        '000081300016056C22A2001C',
      ]),
    );
    final p = launcher.processes.last
      ..out(
        _event({
          'type': 'screen_driver_change',
          'action': 'restore',
          'serial': '000081300016056C22A2001C',
          'ok': true,
        }),
      );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await p.exit(0);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(settings.smoothPhones, {'CHOSEN1'});
    await launcher.processes.first.exit(0);
  });

  test('AC-048-S10 the saved iPhone wins when it is the one in Smooth mode (case and dashes ignored)', () {
    settings.udid = '388855a5602b2d44e545ec8b4c5e45b95cc1ea47';
    screen.smoothDevices = {
      '0000AAAA',
      '388855A5602B2D44E545EC8B4C5E45B95CC1EA47',
    };
    expect(screen.targetUdid, '388855a5602b2d44e545ec8b4c5e45b95cc1ea47');
  });

  test('AC-048-S11 pop out: this window stops streaming, the window opens, closing it brings the stream back', () async {
    final windows = _Windows();
    final c = DeviceScreenController(
      jobs,
      devices,
      settings,
      retryDelay: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 200),
      windows: windows,
    );
    addTearDown(c.dispose);
    c.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    final first = launcher.processes.single;
    final popping = c.popOut();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(first.stdinLines, [
      screenStopWord,
    ], reason: 'stops gracefully first');
    await first.exit(0);
    await popping;
    expect(c.poppedOut, isTrue);
    expect(windows.opened, ['PHONE1']);
    c.start();
    await Future<void>.delayed(Duration.zero);
    expect(launcher.starts, hasLength(1), reason: 'no stream while popped out');

    await c.dockBack();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(windows.closeAsked, isTrue);
    expect(c.poppedOut, isFalse);
    expect(launcher.starts, hasLength(2), reason: 'the panel streams again');
  });

  test('AC-048-S12 touch: starting, on (Home goes to the hub), off with a reason, reset on restart', () async {
    final posted = <Uri>[];
    final c = DeviceScreenController(
      jobs,
      devices,
      settings,
      retryDelay: const Duration(milliseconds: 20),
      stopGrace: const Duration(milliseconds: 200),
      post: (uri) async => posted.add(uri),
    );
    addTearDown(c.dispose);
    c.setVisible(true);
    await Future<void>.delayed(Duration.zero);
    final p = launcher.processes.single..out(_event(_ready));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.touch, ScreenTouchStatus.none);
    await c.pressHome();
    expect(posted, isEmpty, reason: 'no Home before touch is on');

    p.out(_event({'type': 'screen_touch', 'state': 'starting'}));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.touch, ScreenTouchStatus.starting);

    p.out(_event({'type': 'screen_touch', 'available': true}));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.touch, ScreenTouchStatus.on);
    await c.pressHome();
    expect(posted.single.toString(), 'http://127.0.0.1:5/t/button?name=home');

    p.out(
      _event({
        'type': 'screen_touch',
        'available': false,
        'reason': 'not_installed',
        'message': 'The touch helper is not on this iPhone yet.',
      }),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.touch, ScreenTouchStatus.unavailable);
    expect(c.touchReason, 'not_installed');
    expect(c.touchMessage, contains('not on this iPhone'));

    await c.stop();
    expect(c.touch, ScreenTouchStatus.none);
  });
}
