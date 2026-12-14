import 'dart:async';

import 'package:flutter/foundation.dart';

import '../cli/xcross_commands.dart';
import '../cli/xcross_events.dart';
import '../engine/engine_identity.dart';
import 'job.dart';
import 'settings.dart';

/// Health of one readiness area, from real `flutter doctor` checks.
enum Health { ok, warning, failed, checking, unknown }

/// The readiness areas the Overview cards and the status bar show.
enum ReadinessArea {
  flutter,
  swift,
  llvm,
  darwinSdk,

  /// The iOS release compiler (`gen_snapshot`) for the active Flutter
  /// (feature 014).
  iosCompiler,
  auth,
  device,

  /// Push notifications of the open project (feature 016); only shown when
  /// the doctor reports push checks.
  push,
}

/// One area's health and the message of its worst check.
class AreaHealth {
  const AreaHealth(this.health, {this.message, this.checks = const []});

  final Health health;
  final String? message;
  final List<DoctorCheckResult> checks;
}

/// Runs `xcross flutter doctor` (with `XCROSS_EVENTS=ndjson`) and
/// `xcross --version`, and groups the `check` events into areas (feature
/// 013). It never invents a check: an area without checks is `unknown`.
class ReadinessController extends ChangeNotifier {
  ReadinessController(this.jobs, this.settings);

  final JobCenter jobs;
  final Settings settings;

  Job? doctor;
  Job? _versionJob;

  /// First line of `xcross --version`, once known.
  String? cliVersion;

  /// `xcross --version` has been tried at least once (so a null [cliVersion]
  /// means "not installed", not "not asked yet").
  bool versionChecked = false;

  /// What the engine said about itself (`xcross engine info --json`); null
  /// when it said nothing usable.
  EngineIdentity? engine;

  /// Why the app must not build or upload with this engine (it is not the
  /// engine the app needs, or it is too old); null when it may, or while
  /// that is not known yet.
  String? engineProblem;

  /// What is saved about signing in (feature 026); null until read, or
  /// with a CLI that cannot say.
  AuthStatusReport? savedSignIn;

  bool get checking => doctor?.isRunning ?? false;

  /// The checks of the latest doctor run.
  List<DoctorCheckResult> get checks => doctor?.checks ?? const [];

  /// Runs the doctor (in the project folder when one is open).
  Job runDoctor() {
    final job = jobs.run(
      'Doctor',
      XcrossCommands.doctor(),
      workingDirectory: settings.projectPath,
      structured: true,
    );
    doctor?.removeListener(notifyListeners);
    doctor = job..addListener(notifyListeners);
    notifyListeners();
    unawaited(readSavedSignIn());
    return job;
  }

  /// Sign-in and sign-out both run the doctor, so this stays current.
  Future<void> readSavedSignIn() async {
    AuthStatusReport? report;
    final job = jobs.background(
      'Saved sign-in',
      XcrossCommands.authStatus(),
      onEvent: (event) {
        if (event is AuthStatusReport) report = event;
      },
    );
    await job.done;
    savedSignIn = report;
    notifyListeners();
  }

  /// No engine can be started yet (spec 045): the version counts as read,
  /// with nothing found, without running a job that could only fail.
  void markNoEngine() {
    cliVersion = null;
    engine = null;
    engineProblem = null;
    versionChecked = true;
    notifyListeners();
  }

  /// Counts version reads, so an older read never overwrites a newer one.
  int _versionReads = 0;

  /// Reads `xcross --version` and which engine it is, once per call. A call
  /// while a read is running does nothing, unless [again] (another engine
  /// was chosen): then this read replaces the running one.
  Future<void> readVersion({bool again = false}) async {
    if (!again && (_versionJob?.isRunning ?? false)) return;
    final read = ++_versionReads;
    final job = jobs.run('Version', XcrossCommands.version());
    _versionJob = job;
    await job.done;
    if (read != _versionReads) return;
    final line = job.lines
        .skip(1)
        .map((l) => l.text.trim())
        .firstWhere((t) => t.isNotEmpty, orElse: () => '');
    final version = job.status == JobStatus.succeeded && line.isNotEmpty
        ? line
        : null;
    final (identity, problem) = version == null
        ? (null, null)
        : await _readEngineIdentity();
    if (read != _versionReads) return;
    cliVersion = version;
    engine = identity;
    engineProblem = problem;
    versionChecked = true;
    notifyListeners();
  }

  /// Asks the engine who it is. An engine that answers without an identity
  /// (the original xcross, an old build) gets a problem; one that does not
  /// answer in time stays unknown and is not blocked.
  Future<(EngineIdentity?, String?)> _readEngineIdentity({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    Map<String, Object?>? info;
    final job = jobs.background(
      'Engine identity',
      XcrossCommands.engineInfo(),
      onEvent: (event) {
        if (event is EngineInfoReport) info = event.json;
      },
    );
    try {
      await job.done.timeout(timeout);
    } on TimeoutException {
      await job.cancel();
      return (null, null);
    }
    final identity = info == null ? null : EngineIdentity.fromJson(info!);
    return (identity, EngineIdentity.problemOf(identity));
  }

  /// The area a check belongs to, from its name; `null` for checks that
  /// are not about host readiness (the project itself, the host OS).
  static ReadinessArea? areaOf(DoctorCheckResult check) {
    final name = check.name.toLowerCase();
    if (check.section == 'Push notifications' ||
        name.startsWith('push ') ||
        name == 'firebase config') {
      return ReadinessArea.push;
    }
    if (name.contains('darwin sdk')) return ReadinessArea.darwinSdk;
    // the iOS linker ("Darwin SDK is not installed."). That is the Xcode SDK's
    // problem, not LLVM's: attribute it there so LLVM is not shown red.
    if ((name == 'ios clang' || name == 'ios linker') &&
        check.message.toLowerCase().contains('darwin sdk is not installed')) {
      return ReadinessArea.darwinSdk;
    }
    // sign-in area, not a check without a home.
    if (name == 'app store signing') return ReadinessArea.auth;
    // "AOT compiler (release)": only the release compiler decides readiness.
    if (name.contains('aot compiler')) {
      return name.contains('release') ? ReadinessArea.iosCompiler : null;
    }
    if (name.contains('flutter sdk') || name == 'flutter') {
      return ReadinessArea.flutter;
    }
    if (name.contains('swift') || name.contains('sdkroot')) {
      return ReadinessArea.swift;
    }
    if (name.contains('clang') ||
        name.contains('llvm') ||
        name.contains('linker') ||
        name.contains('lld')) {
      return ReadinessArea.llvm;
    }
    if (name.contains('auth') || name.contains('credential')) {
      return ReadinessArea.auth;
    }
    if (name.contains('device')) return ReadinessArea.device;
    return null;
  }

  /// Health of [area] from the latest checks.
  AreaHealth area(ReadinessArea area) {
    final matching = [
      for (final check in checks)
        if (areaOf(check) == area) check,
    ];
    if (matching.isEmpty) {
      return AreaHealth(checking ? Health.checking : Health.unknown);
    }
    DoctorCheckResult? worst(String status) =>
        matching.where((c) => c.status == status).firstOrNull;
    final failure = worst('failure');
    if (failure != null) {
      return AreaHealth(
        Health.failed,
        message: '${failure.name}: ${failure.message}',
        checks: matching,
      );
    }
    final warning = worst('warning');
    if (warning != null) {
      return AreaHealth(
        Health.warning,
        message: '${warning.name}: ${warning.message}',
        checks: matching,
      );
    }
    return AreaHealth(
      Health.ok,
      message: matching.first.message,
      checks: matching,
    );
  }

  /// Toolchain summary (Flutter, Swift, LLVM, Darwin SDK, iOS compiler) for
  /// the status bar.
  AreaHealth get toolchain => _combine([
    ReadinessArea.flutter,
    ReadinessArea.swift,
    ReadinessArea.llvm,
    ReadinessArea.darwinSdk,
    ReadinessArea.iosCompiler,
  ]);

  /// Sign-in health. The doctor skips its Authentication check when the device
  /// tools fail, so with no auth check at all the saved sign-in (`auth status`)
  /// decides (spec 037-B), instead of leaving "Signing" unknown.
  AreaHealth get signing {
    final fromDoctor = area(ReadinessArea.auth);
    if (fromDoctor.health != Health.unknown) return fromDoctor;
    final key = savedSignIn?.apiKey;
    if (key == null) return fromDoctor;
    if (key.problem != null) {
      return AreaHealth(
        Health.failed,
        message: 'The saved key cannot be used: ${key.problem}',
      );
    }
    if (!key.privateKeyFound) {
      return AreaHealth(
        Health.failed,
        message: 'The private key file is gone: ${key.privateKeyPath ?? ''}',
      );
    }
    if (key.isIndividual) {
      return const AreaHealth(
        Health.warning,
        message: 'The saved key is an individual key, which cannot sign.',
      );
    }
    return AreaHealth(
      Health.ok,
      message: 'Team key ${key.keyId ?? ''} is saved.'.replaceAll('  ', ' '),
    );
  }

  AreaHealth get device => area(ReadinessArea.device);

  /// Whether a doctor run finished with at least one failing area.
  bool get needsSetup =>
      !checking &&
      ReadinessArea.values.any(
        // Push is about the project, not the computer.
        (a) => a != ReadinessArea.push && area(a).health == Health.failed,
      );

  AreaHealth _combine(List<ReadinessArea> areas) {
    final all = [for (final a in areas) area(a)];
    for (final health in [Health.failed, Health.warning]) {
      final hit = all.where((a) => a.health == health).firstOrNull;
      if (hit != null) return hit;
    }
    if (all.any((a) => a.health == Health.checking)) {
      return const AreaHealth(Health.checking);
    }
    if (all.every((a) => a.health == Health.ok)) {
      return const AreaHealth(Health.ok);
    }
    return const AreaHealth(Health.unknown);
  }

  @override
  void dispose() {
    doctor?.removeListener(notifyListeners);
    super.dispose();
  }
}
