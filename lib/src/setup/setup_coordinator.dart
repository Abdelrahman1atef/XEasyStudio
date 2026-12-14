import 'dart:async';

import '../state/devices.dart';
import '../state/project_health.dart';
import '../state/readiness.dart';
import '../state/requirements.dart';
import '../state/settings.dart';
import 'setup_controller.dart';
// the IDE layout: the checks, when the setup page opens, and the engine
// update checks (start-up, hourly, window focus).

class SetupCoordinator {
  SetupCoordinator({
    required this.settings,
    required this.readiness,
    required this.devices,
    required this.requirements,
    required this.setup,
    required this.projectHealth,
    this.engineAvailable,
  });

  final Settings settings;
  final ReadinessController readiness;
  final DeviceController devices;
  final RequirementsController requirements;
  final SetupController setup;
  final ProjectHealthController projectHealth;

  /// Whether an engine can be started at all (the default `xcross` is on
  /// PATH, or a chosen file exists). Null: assume it can (tests, Linux).
  final Future<bool> Function()? engineAvailable;

  Timer? _updates;
  bool _setupShown = false;
  bool _checksStarted = false;
  bool _attached = false;
  Future<void> Function()? _openSetup;

  /// Starts the checks and opens the setup page when it is needed. Called by
  /// the window once, after its first frame. [startupChecks] is false in
  /// tests that drive everything themselves.
  Future<void> start({
    required bool startupChecks,
    required Future<void> Function() openSetup,
  }) async {
    _openSetup = openSetup;
    if (!startupChecks || _attached) return;
    _attached = true;
    final available = await (engineAvailable?.call() ?? Future.value(true));
    if (!_attached) return;
    unawaited(setup.refresh());
    if (!available) {
      // No engine yet: nothing that runs it starts (it would only fail);
      // the setup page opens with the engine ticked. The checks start when
      // it is installed.
      readiness.markNoEngine();
      readiness.addListener(_engineArrived);
      await _maybeOpenSetup(force: true);
      return;
    }
    await _startChecks();
  }

  Future<void> _startChecks() async {
    if (_checksStarted) return;
    _checksStarted = true;
    unawaited(devices.refresh());
    // Feature 017: plug/unplug updates the device list live.
    devices.watch();
    final version = readiness.readVersion();
    projectHealth.ensureLoaded();
    final doctor = readiness.runDoctor();
    // A newer engine with fixes: builds wait until it is updated.
    unawaited(version.then((_) => requirements.checkEngineUpdate()));
    _updates ??= Timer.periodic(
      RequirementsController.updateCheckEvery,
      (_) => requirements.checkEngineUpdate(ifStale: true),
    );
    await Future.wait([version, doctor.done]);
    await _maybeOpenSetup();
  }

  /// The engine was installed from the setup page: start what waited for it.
  void _engineArrived() {
    if (readiness.cliVersion == null || _checksStarted) return;
    readiness.removeListener(_engineArrived);
    _checksStarted = true;
    devices.watch();
    projectHealth.ensureLoaded();
    unawaited(requirements.checkEngineUpdate());
    _updates ??= Timer.periodic(
      RequirementsController.updateCheckEvery,
      (_) => requirements.checkEngineUpdate(ifStale: true),
    );
  }

  /// Show setup on first use, then only for an actionable required problem.
  Future<void> _maybeOpenSetup({bool force = false}) async {
    final open = _openSetup;
    if (open == null || _setupShown || !_attached) return;
    if (settings.skipRequirementsAtLaunch) return;
    if (!force &&
        settings.requirementsSeen &&
        !requirements.needsAttention) {
      return;
    }
    _setupShown = true;
    // Saved in the background: the page must not wait for the disk.
    unawaited(settings.update((s) => s.requirementsSeen = true));
    await open();
  }

  /// The window came back to the front: a newer engine may be out.
  void windowFocused() {
    if (_checksStarted) unawaited(requirements.checkEngineUpdate(ifStale: true));
  }

  /// The window that started this closed (tests open several).
  void stop() {
    _attached = false;
    _updates?.cancel();
    _updates = null;
    readiness.removeListener(_engineArrived);
    _openSetup = null;
  }
}
