import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cli/xcross_commands.dart';
import '../cli/xcross_events.dart';
import 'devices.dart';
import 'job.dart';
import 'settings.dart';

/// What Studio writes to `xcross screen stream` to stop it gracefully. Not
/// plain "stop": [Job.send] hides sent text in later output, and the engine's
/// events contain "stopped".
const screenStopWord = 'xcross-screen-stop';

/// Opens the iPhone screen in its own window (a second, screen-only Studio
/// window) and closes it again (feature 048 pop-out).
abstract interface class ScreenWindowHost {
  /// Opens the window for [udid]; completes when the window is closed.
  Future<void> open(String udid);

  /// Asks the window to close (it stops its stream first).
  Future<void> close();
}

/// How an iPhone is connected to this PC (Windows): through Apple's own USB
/// driver, or through Studio's screen driver for the fast live picture.
enum PhoneMode { standard, smooth }

/// Where the live iPhone screen is (feature 048).
enum ScreenPhase {
  /// Not running (panel hidden, or no iPhone chosen).
  idle,

  /// `xcross screen stream` started, nothing heard yet.
  starting,

  /// The engine reports a step (driver, trust, configuration…).
  preparing,

  /// The picture is on 127.0.0.1; [DeviceScreenController.ready] has the URLs.
  live,

  /// The stream ended while the panel is open: retrying (unplugged, replug…).
  reconnecting,

  /// Ended for a reason a retry cannot fix (no helper in this engine).
  ended,
}

/// Taps and swipes on the live screen (feature 048).
enum ScreenTouchStatus {
  /// No touch for this picture (yet).
  none,

  /// The engine is starting the touch helper on the iPhone.
  starting,

  /// Clicks on the picture reach the iPhone.
  on,

  /// Touch could not start; [DeviceScreenController.touchMessage] says why.
  unavailable,
}

/// Runs `xcross screen stream` for the chosen iPhone while the Device screen
/// panel is visible, follows plug/unplug, and asks the shell to open the
/// panel when an iPhone connects (owner decision, `showScreenOnConnect`).
///
/// Stopping is graceful: Studio writes `stop` so the helper can put the
/// iPhone's USB configuration back, and only kills the job after [stopGrace].
class DeviceScreenController extends ChangeNotifier {
  DeviceScreenController(
    this.jobs,
    this.devices,
    this.settings, {
    this.retryDelay = const Duration(seconds: 3),
    this.stopGrace = const Duration(seconds: 6),
    this.smoothPoll,
    this.windows,
    Future<void> Function(Uri)? post,
    Future<void> Function(Uri, String)? postJson,
  }) : _post = post ?? _httpPost,
       _postJson = postJson ?? _httpPostJson {
    devices.addListener(_onDevices);
    _known = _connectedIds();
    final poll = smoothPoll;
    if (poll != null) {
      _pollTimer = Timer.periodic(poll, (_) => pollSmoothDevices());
      pollSmoothDevices();
    }
  }

  final JobCenter jobs;
  final DeviceController devices;
  final Settings settings;
  final Duration retryDelay;
  final Duration stopGrace;

  /// How often to look for iPhones on the Smooth mode driver (Windows), which
  /// Apple's device service does not list; null = never (tests, Linux).
  final Duration? smoothPoll;

  /// Opens the pop-out window; null = no pop-out (tests, other platforms).
  final ScreenWindowHost? windows;

  final Future<void> Function(Uri) _post;
  final Future<void> Function(Uri, String) _postJson;

  /// Touch for the current picture.
  ScreenTouchStatus touch = ScreenTouchStatus.none;

  /// Why touch is off (or the engine's last word on it).
  String touchMessage = '';

  /// `not_installed` when the touch helper is not on the iPhone yet.
  String? touchReason;

  /// Touch goes through Studio's own fast helper (not WebDriverAgent).
  bool touchFast = false;

  /// The viewer's address while touch is on, else null.
  Uri? get _touchViewer {
    final viewer = ready?.viewer;
    if (viewer == null || viewer.isEmpty || touch != ScreenTouchStatus.on) {
      return null;
    }
    return Uri.parse(viewer);
  }

  /// The picture is Apple's own screen service (iOS 27 and later): its viewer
  /// takes buttons as JSON; the helper's viewer (older iPhones) as a query.
  bool get _appleScreen => ready?.method == 'coredevice';

  /// Presses the iPhone's Home button.
  Future<void> pressHome() async {
    final viewer = _touchViewer;
    if (viewer == null) return;
    if (_appleScreen) {
      await _postJson(viewer.resolve('button'), '{"name":"home"}');
    } else {
      await _post(viewer.resolve('button?name=home'));
    }
  }

  /// Whether Studio can open the app switcher on this iPhone. iOS 27: Home
  /// twice, quickly (measured on a real iPhone). iOS 16 to 26 (no Home button
  /// on the iPhone X): not possible. Measured on an iPhone X: the touch helper's
  /// swipe from the bottom edge scrolls the app instead of reaching the system
  /// (a quick flick, a slow drag with a rest), and Home twice only goes Home,
  /// because iOS lets only the system itself do the swipe-up gesture.
  bool get canOpenAppSwitcher => _appleScreen;

  /// Opens the app switcher where [canOpenAppSwitcher].
  Future<void> openAppSwitcher() async {
    final viewer = _touchViewer;
    if (viewer == null || !_appleScreen) return;
    final button = viewer.resolve('button');
    await _postJson(button, '{"name":"home"}');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await _postJson(button, '{"name":"home"}');
  }

  static Future<void> _httpPostJson(Uri uri, String body) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(uri);
      request.headers
        ..contentType = ContentType.json
        ..set('origin', uri.origin);
      request.write(body);
      await (await request.close()).drain<void>();
    } on Object {
      // The picture stays; a lost button press is not worth an error.
    } finally {
      client.close();
    }
  }

  static Future<void> _httpPost(Uri uri) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(uri);
      await (await request.close()).drain<void>();
    } on Object {
      // The picture stays; a lost button press is not worth an error.
    } finally {
      client.close();
    }
  }

  /// The running (or last) touch helper install; its console shows sign-in
  /// prompts and details.
  Job? touchSetupJob;

  /// The install's current step, while it runs.
  String touchSetupDetail = '';

  /// How the last touch helper install ended.
  TouchSetupDone? lastTouchSetup;

  bool get touchSetupBusy => touchSetupJob?.isRunning ?? false;

  /// Installs the touch helper on the iPhone (signed with the user's Apple
  /// account), then starts the stream again so touch comes up.
  Future<TouchSetupDone?> installTouchHelper() async {
    final id = udid ?? targetUdid;
    if (id == null || touchSetupBusy) return null;
    TouchSetupDone? result;
    touchSetupDetail = 'Starting';
    lastTouchSetup = null;
    final job = jobs.run(
      'Install touch helper',
      XcrossCommands.screenTouchSetup(id),
      onEvent: (event) {
        if (event is TouchSetupStep) {
          touchSetupDetail = event.detail;
          _notify();
        } else if (event is TouchSetupDone) {
          result = event;
        }
      },
    );
    touchSetupJob = job;
    _notify();
    await job.done;
    final done =
        result ??
        const TouchSetupDone(
          ok: false,
          bundleId: null,
          step: null,
          message:
              'The install stopped before it finished. The console has '
              'the details.',
        );
    lastTouchSetup = done;
    _notify();
    if (done.ok) await restartTouch();
    return done;
  }

  /// Starts the stream again, which starts the touch helper again.
  Future<void> restartTouch() async {
    if (running) await stop();
    start();
  }

  void _resetTouch() {
    touch = ScreenTouchStatus.none;
    touchMessage = '';
    touchReason = null;
    touchFast = false;
  }

  /// The classic layout's right-side dock is open (the IDE layout uses its
  /// tool window instead).
  final ValueNotifier<bool> panelOpen = ValueNotifier(false);

  /// The screen is shown in its own window; this window does not stream.
  bool poppedOut = false;

  /// Shows the screen in its own window (like Android Studio's floating
  /// Running Devices window). This window's stream stops first, so the two
  /// never fight over the iPhone.
  Future<void> popOut() async {
    final host = windows;
    final id = targetUdid;
    if (host == null || id == null || poppedOut) return;
    await stop();
    poppedOut = true;
    _notify();
    unawaited(
      host.open(id).whenComplete(() {
        poppedOut = false;
        if (visible) start();
        _notify();
      }),
    );
  }

  /// Before the app exits: close the pop-out window politely and stop this
  /// window's stream, so the helper puts the iPhone's USB mode back (a killed
  /// helper leaves the iPhone in capture mode until it is replugged).
  Future<void> shutdown() async {
    if (poppedOut) await dockBack();
    await stop();
  }

  /// Closes the pop-out window; the screen comes back to the panel.
  Future<void> dockBack() async => windows?.close();

  /// Serials of the iPhones on the Smooth mode driver right now.
  Set<String> smoothDevices = {};

  Timer? _pollTimer;
  Job? _pollJob;

  /// One `xcross screen devices` run; a newly found iPhone asks to open the
  /// panel (like a newly listed one) and starts the stream when visible.
  void pollSmoothDevices() {
    if (_disposed || poppedOut || (_pollJob?.isRunning ?? false) || running) {
      return;
    }
    _pollJob = jobs.background(
      'Find iPhones in Smooth mode',
      XcrossCommands.screenDevices(),
      onEvent: (event) {
        if (event is! ScreenSmoothDevices) return;
        final found = {for (final s in event.serials) _norm(s)};
        final added = found.difference(smoothDevices);
        smoothDevices = found;
        unawaited(_restoreStrays(found));
        if (added.isNotEmpty && settings.showScreenOnConnect) openRequests++;
        if (added.isNotEmpty && visible && !running) start();
        _notify();
      },
    );
  }

  static String _norm(String id) => id.replaceAll('-', '').toUpperCase();

  /// Serials already given back to Apple's driver by [_restoreStrays] in this
  /// run (one try each, so a declined Windows prompt is not asked again).
  final Set<String> _strayTried = {};

  /// Smooth mode is chosen per iPhone, but Windows hands the Smooth mode
  /// driver to every iPhone of the same family that is plugged in later. Any
  /// iPhone on that driver that the user did not choose gets Apple's driver
  /// back by itself (one Windows prompt).
  Future<void> _restoreStrays(Set<String> found) async {
    var chosen = {for (final s in settings.smoothPhones) _norm(s)};
    if (chosen.isEmpty) {
      // Phones put in Smooth mode before this list existed: keep them all
      // (the selected phone may be another one at that moment).
      if (found.isNotEmpty) {
        chosen = {...found};
        await settings.update((s) => s.smoothPhones = chosen);
      }
      return;
    }
    for (final serial in found.difference(chosen)) {
      if (_disposed || driverBusy || _strayTried.contains(serial)) continue;
      _strayTried.add(serial);
      await _switchDriver('restore', serial: serial, auto: true);
    }
  }

  ScreenPhase phase = ScreenPhase.idle;

  /// The iPhone being shown.
  String? udid;

  /// The engine's last `screen_ready` (URLs, size, method, touch).
  ScreenReady? ready;

  double fps = 0;
  double mbps = 0;

  /// The last `screen_preparing` detail, for the panel's message.
  String preparing = '';

  /// Why the last stream ended, if it did.
  ScreenEnd? lastEnd;

  /// The model id the phone reported (e.g. `iPhone10,6`), for the frame.
  String? productType;

  /// Whether the panel is on screen; the stream only runs while it is.
  bool visible = false;

  /// Bumped when an iPhone connects and the panel should open.
  int openRequests = 0;

  /// A Smooth mode switch is running (Windows permission prompt, driver).
  bool driverBusy = false;

  /// The last Smooth mode switch result, for the panel's message.
  ScreenDriverChange? lastDriverChange;

  /// Smooth mode on for the chosen iPhone: Windows asks for permission once,
  /// then the stream starts again (or the user replugs the cable first).
  Future<ScreenDriverChange?> enableSmoothMode() => _switchDriver('enable');

  /// Apple's driver back for the chosen iPhone (Build & Run, install, logs).
  Future<ScreenDriverChange?> restoreAppleDriver() => _switchDriver('restore');

  Future<ScreenDriverChange?> _switchDriver(
    String action, {
    String? serial,
    bool auto = false,
  }) async {
    final id = serial ?? targetUdid;
    if (id == null || driverBusy) return null;
    driverBusy = true;
    lastDriverChange = null;
    _notify();
    final showing = udid != null && _norm(udid!) == _norm(id);
    if (running && (!auto || showing)) await stop();
    final done = Completer<ScreenDriverChange?>();
    final job = jobs.background(
      action == 'enable' ? 'Turn on Smooth mode' : 'Restore Apple driver',
      XcrossCommands.screenDriver(action, udid: id),
      onEvent: (event) {
        if (event is ScreenDriverChange && !done.isCompleted) {
          done.complete(event);
        }
      },
    );
    await job.done;
    if (!done.isCompleted) done.complete(null);
    final change = await done.future;
    driverBusy = false;
    lastDriverChange =
        change ??
        const ScreenDriverChange(
          ok: false,
          message: 'The driver switch did not answer.',
          replug: false,
          rolledBack: false,
        );
    if (change?.ok ?? false) {
      final key = _norm(id);
      if (action == 'enable') {
        await settings.update((s) => s.smoothPhones = {...s.smoothPhones, key});
      } else if (!auto) {
        await settings.update(
          (s) => s.smoothPhones = {...s.smoothPhones}..remove(key),
        );
      }
    }
    if (visible && action == 'enable') start();
    _notify();
    return change;
  }

  Job? _job;
  Timer? _retry;
  bool _disposed = false;
  Set<String> _known = {};

  /// The chosen iPhone: the selected connected one, else the saved choice
  /// (a phone in Smooth mode is not listed by Apple's device service).
  String? get targetUdid {
    final listed = devices.selected?.udid;
    if (listed != null) return listed;
    final saved = settings.udid;
    if (smoothDevices.isEmpty) return saved;
    // An iPhone in Smooth mode: the saved one if it is there, else the first.
    if (saved != null && smoothDevices.contains(_norm(saved))) return saved;
    return smoothDevices.first;
  }

  bool get running => _job?.isRunning ?? false;

  void setVisible(bool value) {
    if (visible == value) return;
    visible = value;
    if (value) {
      start();
    } else {
      unawaited(stop());
    }
    _notify();
  }

  /// How the chosen iPhone is connected to this PC right now: Apple's driver
  /// (`standard`), Studio's screen driver (`smooth`), or null when no iPhone is
  /// there. Read from what is found, never switched by itself.
  PhoneMode? get phoneMode {
    final id = targetUdid;
    if (id == null) return null;
    if (smoothDevices.contains(_norm(id))) return PhoneMode.smooth;
    if (devices.selected != null) return PhoneMode.standard;
    return null;
  }

  /// Whether the Smooth mirror can be used with this iPhone: iOS 27 and later
  /// show their screen through Apple's own service, no driver is switched.
  bool get smoothMirrorApplies {
    final major = int.tryParse(
      (devices.selected?.osVersion ?? '').split('.').first,
    );
    return major == null || major < 27;
  }

  /// Starts (or restarts) the stream for [targetUdid] while visible.
  void start() {
    final id = targetUdid;
    if (_disposed || !visible || id == null || driverBusy || poppedOut) return;
    if (running && udid == id) return;
    _retry?.cancel();
    if (udid != id) {
      // Another iPhone: nothing of the last one stays on the panel (its model
      // name, its touch helper install result).
      productType = null;
      lastTouchSetup = null;
      touchSetupDetail = '';
    }
    udid = id;
    phase = ScreenPhase.starting;
    ready = null;
    fps = 0;
    mbps = 0;
    lastEnd = null;
    _resetTouch();
    final job = jobs.background(
      'iPhone screen',
      XcrossCommands.screenStream(id),
      onEvent: _onEvent,
    );
    _job = job;
    unawaited(
      job.done.then((_) {
        if (_disposed || _job != job) return;
        _job = null;
        ready = null;
        _resetTouch();
        final reason = lastEnd?.reason;
        if (visible && reason == 'driver_needed') {
          // Waits for the user's Smooth mode choice (or a replug), no retry.
          phase = ScreenPhase.reconnecting;
        } else if (visible && reason != 'helper_missing') {
          phase = ScreenPhase.reconnecting;
          _retry = Timer(retryDelay, start);
        } else {
          phase = lastEnd == null ? ScreenPhase.idle : ScreenPhase.ended;
        }
        _notify();
      }),
    );
    _notify();
  }

  void _onEvent(XcrossEvent event) {
    switch (event) {
      case ScreenPreparing(:final detail, :final step):
        if (phase != ScreenPhase.live) phase = ScreenPhase.preparing;
        preparing = detail.isEmpty ? step : detail;
      case ScreenDevice(:final productType):
        this.productType = productType;
      case ScreenReady():
        ready = event;
        phase = ScreenPhase.live;
      case ScreenStats(:final fps, :final mbps):
        this.fps = fps;
        this.mbps = mbps;
      case ScreenTouchState(:final starting, :final available):
        touch = starting
            ? ScreenTouchStatus.starting
            : available
            ? ScreenTouchStatus.on
            : ScreenTouchStatus.unavailable;
        touchMessage = event.message;
        touchReason = event.reason;
        touchFast = event.fast;
      case ScreenEnd():
        lastEnd = event;
      default:
        return;
    }
    _notify();
  }

  /// Stops the stream: `stop` first, a kill only after [stopGrace].
  Future<void> stop() async {
    _retry?.cancel();
    final job = _job;
    _job = null;
    if (job != null && job.isRunning) {
      job.send(screenStopWord);
      await job.done.timeout(
        stopGrace,
        onTimeout: () async {
          await job.cancel();
          return JobStatus.cancelled;
        },
      );
    }
    phase = ScreenPhase.idle;
    ready = null;
    fps = 0;
    _resetTouch();
    _notify();
  }

  Set<String> _connectedIds() => {
    for (final device in devices.devices ?? const <ConnectedDevice>[])
      device.udid,
  };

  void _onDevices() {
    final ids = _connectedIds();
    final added = ids.difference(_known);
    _known = ids;
    if (added.isNotEmpty && settings.showScreenOnConnect) {
      openRequests++;
      _notify();
    }
    if (visible && !running && phase != ScreenPhase.ended) start();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _pollTimer?.cancel();
    if (poppedOut) unawaited(windows?.close());
    panelOpen.dispose();
    devices.removeListener(_onDevices);
    final job = _job;
    if (job != null && job.isRunning) {
      job.send(screenStopWord);
      unawaited(
        job.done.timeout(
          stopGrace,
          onTimeout: () async {
            await job.cancel();
            return JobStatus.cancelled;
          },
        ),
      );
    }
    super.dispose();
  }
}
