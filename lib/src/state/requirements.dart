import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cli/xcross_commands.dart';
import '../engine/engine_installer.dart';
import '../product.dart';
import 'devices.dart';
import 'job.dart';
import 'readiness.dart';
import 'settings.dart';
// doctor checks (ReadinessController); every install or removal is a job or an
// engine install that the UI confirms first.

enum RequirementId {
  engine,
  hostTools,
  flutterSdk,
  xcodeSdk,
  teamKey,
  iphone,
  project,
}

enum RequirementState { ready, missing, checking, working, needsYou, failed }

/// A host tool `XCROSS_SETUP_ONLY` can install (setup/direct.ps1).
enum HostTool {
  swift('swift', 'Swift'),
  llvm('llvm', 'LLVM'),
  python('python', 'Python + pymobiledevice3'),
  vs('vs', 'Visual Studio Build Tools');

  const HostTool(this.setupKey, this.label);

  /// The value for `XCROSS_SETUP_ONLY`.
  final String setupKey;
  final String label;
}

class Requirement {
  const Requirement({
    required this.id,
    required this.state,
    this.detail,
    this.optional = false,
  });

  final RequirementId id;
  final RequirementState state;

  /// The row's one-line status in words (version, what is missing, why).
  final String? detail;
  final bool optional;

  bool get ready => state == RequirementState.ready;
}

class RequirementsController extends ChangeNotifier {
  RequirementsController({
    required this.readiness,
    required this.devices,
    required this.settings,
    required this.jobs,
    this.engine,
    bool? windows,
  }) : windows = windows ?? Platform.isWindows,
       _lastProject = settings.projectPath {
    readiness.addListener(notifyListeners);
    devices.addListener(_changed);
    settings.addListener(_changed);
  }

  // ----- Re-check when the world changes (spec 037-C) ------------------------

  String? _lastProject;
  Set<String>? _lastUdids;
  bool _rerunQueued = false;

  /// How many times a change made this re-run the doctor (for tests).
  int rechecksFromChanges = 0;

  /// The open project changed, or an iPhone was plugged in or unplugged: the
  /// doctor's answers (project checks, device checks) are stale, so ask again.
  /// The first device listing is the baseline, not a change. A change while the
  /// doctor is running queues one more run instead of stacking runs.
  void _changed() {
    notifyListeners();
    var changed = false;
    final project = settings.projectPath;
    if (project != _lastProject) {
      _lastProject = project;
      changed = true;
    }
    final list = devices.devices;
    if (list != null) {
      final udids = {for (final d in list) d.udid};
      final previous = _lastUdids;
      _lastUdids = udids;
      if (previous != null && !setEquals(previous, udids)) changed = true;
    }
    if (changed && !_disposed) _recheckSoon();
  }

  void _recheckSoon() {
    rechecksFromChanges++;
    if (readiness.checking) {
      if (!_rerunQueued) {
        _rerunQueued = true;
        // Whoever started the running doctor, run once more when it ends.
        unawaited(
          readiness.doctor?.done.then((_) {
            if (_rerunQueued && !_disposed) {
              _rerunQueued = false;
              readiness.runDoctor();
            }
          }),
        );
      }
      return;
    }
    final job = readiness.runDoctor();
    unawaited(
      job.done.then((_) {
        if (_rerunQueued && !_disposed) {
          _rerunQueued = false;
          readiness.runDoctor();
        }
      }),
    );
  }

  final ReadinessController readiness;
  final DeviceController devices;
  final Settings settings;
  final JobCenter jobs;

  /// Null in tests that do not install an engine.
  final EngineInstaller? engine;
  final bool windows;

  /// The running job of each row (host tools, Flutter, Xcode SDK, key).
  final Map<RequirementId, Job> _jobs = {};

  /// The engine install in progress, and the last one's outcome.
  bool engineBusy = false;
  EngineInstallStep? engineStep;
  double? engineFraction;
  String? engineError;

  // ----- Engine updates ------------------------------------------------------

  /// What the last update check found (only for the engine the app installed).
  EngineUpdateStatus engineUpdate = EngineUpdateStatus.unknown;

  /// An update was tried and did not work: builds are not held back for the
  /// rest of this session, so a GitHub outage never stops anyone working.
  bool engineUpdateFailed = false;

  DateTime? _lastUpdateCheck;
  bool _checkingUpdate = false;

  /// How often [checkEngineUpdate] asks again when called with `ifStale`.
  static const updateCheckEvery = Duration(hours: 1);

  /// Whether the engine in use is the one this app installed (not one chosen
  /// by hand, a developer's build, or the copy next to the app).
  bool get usesManagedEngine =>
      engine != null &&
      settings.invocation.isDefault &&
      settings.bundledXcross == null &&
      settings.managedXcross != null;

  /// Why builds and uploads wait: a newer engine, with fixes, is released.
  /// Null when there is none, or after an update failed.
  String? get engineUpdateReason {
    if (engineUpdate != EngineUpdateStatus.available ||
        !usesManagedEngine ||
        engineUpdateFailed) {
      return null;
    }
    return engineBusy
        ? 'The xcross engine is updating. Builds and uploads can start when '
              'it is done.'
        : 'Update the xcross engine first: a new version with build fixes '
              'is ready. Click "Update engine" at the top of the window '
              '(about a minute).';
  }

  /// Asks the public release whether a newer engine is out. With [ifStale],
  /// only when the last check is older than [updateCheckEvery].
  Future<void> checkEngineUpdate({bool ifStale = false}) async {
    final installer = engine;
    if (installer == null || _checkingUpdate || engineBusy) return;
    if (!usesManagedEngine) {
      if (engineUpdate != EngineUpdateStatus.unknown) {
        engineUpdate = EngineUpdateStatus.unknown;
        notifyListeners();
      }
      return;
    }
    final last = _lastUpdateCheck;
    if (ifStale &&
        last != null &&
        DateTime.now().difference(last) < updateCheckEvery) {
      return;
    }
    _checkingUpdate = true;
    try {
      final status = await installer.checkForUpdate();
      _lastUpdateCheck = DateTime.now();
      // Offline or GitHub down: keep what the last check found.
      if (status != EngineUpdateStatus.unknown) engineUpdate = status;
    } finally {
      _checkingUpdate = false;
    }
    if (!_disposed) notifyListeners();
  }

  /// Installs the latest engine in place of the current one.
  Future<bool> updateEngine() async {
    if (jobs.anyRunning) {
      engineError =
          'Wait for the running task to finish (or stop it), then update '
          'the engine.';
      notifyListeners();
      return false;
    }
    final ok = await installEngine();
    if (!ok) engineUpdateFailed = true;
    if (!_disposed) notifyListeners();
    return ok;
  }

  /// Host tools being installed now.
  final Set<HostTool> _toolsRunning = {};

  bool _disposed = false;

  Job? jobOf(RequirementId id) => _jobs[id];

  @override
  void dispose() {
    _disposed = true;
    readiness.removeListener(notifyListeners);
    devices.removeListener(_changed);
    settings.removeListener(_changed);
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ----- Status --------------------------------------------------------------

  bool get _checking => readiness.checking;

  /// No engine runs yet (spec 045), so nothing it checks can be known: those
  /// rows say so instead of "Checkingâ€¦" forever.
  bool get _noEngine =>
      readiness.versionChecked &&
      readiness.cliVersion == null &&
      !readiness.checking &&
      readiness.checks.isEmpty;

  /// Host tools the doctor reports missing, in install order.
  List<HostTool> get missingHostTools {
    final missing = <HostTool>[];
    bool failed(ReadinessArea area) =>
        readiness.area(area).health == Health.failed;
    if (windows && _vsMissing) missing.add(HostTool.vs);
    if (failed(ReadinessArea.swift)) missing.add(HostTool.swift);
    if (failed(ReadinessArea.llvm)) missing.add(HostTool.llvm);
    if (_pythonMissing) missing.add(HostTool.python);
    return missing;
  }

  bool _checkFails(bool Function(String name) test) => [
    for (final c in readiness.checks)
      if (c.status == 'failure' && test(c.name.toLowerCase())) c,
  ].isNotEmpty;

  bool get _vsMissing =>
      _checkFails((n) => n.contains('visual studio') || n.contains('msvc'));

  bool get _pythonMissing => _checkFails(
    (n) => n == 'device tools' || n.contains('pymobiledevice') || n == 'python',
  );

  Requirement row(RequirementId id) {
    switch (id) {
      case RequirementId.engine:
        if (engineBusy) {
          return const Requirement(
            id: RequirementId.engine,
            state: RequirementState.working,
            detail: 'Installing xcrossâ€¦',
          );
        }
        if (readiness.cliVersion != null) {
          // An xcross the app did not install may not be the engine it needs
          // (the original from GitHub, an old build): not ready, with why.
          if (readiness.engineProblem case final problem?) {
            return Requirement(
              id: id,
              state: RequirementState.failed,
              detail: '${readiness.cliVersion}: $problem',
            );
          }
          if (engineUpdateReason != null) {
            return Requirement(
              id: id,
              state: RequirementState.needsYou,
              detail:
                  '${readiness.cliVersion}: a new version with build fixes '
                  'is ready. Update it before you build.',
            );
          }
          return Requirement(
            id: id,
            state: RequirementState.ready,
            detail: readiness.cliVersion,
          );
        }
        if (!readiness.versionChecked) {
          return const Requirement(
            id: RequirementId.engine,
            state: RequirementState.checking,
          );
        }
        final path = chosenEngine;
        if (engineError == null && path != null) {
          return Requirement(
            id: id,
            state: RequirementState.failed,
            detail:
                'xcross could not be started from $path. Choose another '
                'file, or clear the field to use the engine $productName '
                'installs.',
          );
        }
        return Requirement(
          id: id,
          state: engineError != null
              ? RequirementState.failed
              : RequirementState.missing,
          detail: engineError ?? 'xcross is not installed.',
        );
      case RequirementId.hostTools:
        if (_toolsRunning.isNotEmpty) {
          return Requirement(
            id: id,
            state: RequirementState.working,
            detail:
                'Installing ${_toolsRunning.map((t) => t.label).join(', ')}â€¦',
          );
        }
        if (_checking && readiness.checks.isEmpty) {
          return const Requirement(
            id: RequirementId.hostTools,
            state: RequirementState.checking,
          );
        }
        if (_noEngine) {
          return const Requirement(
            id: RequirementId.hostTools,
            state: RequirementState.missing,
            detail: 'Install them from the tools list.',
          );
        }
        final missing = missingHostTools;
        if (missing.isEmpty) {
          final unknown =
              readiness.area(ReadinessArea.swift).health == Health.unknown;
          return Requirement(
            id: id,
            state: unknown ? RequirementState.checking : RequirementState.ready,
            detail: unknown ? null : 'All tools are installed.',
          );
        }
        return Requirement(
          id: id,
          state: RequirementState.missing,
          detail: 'Missing tools: ${missing.map((t) => t.label).join(', ')}.',
        );
      case RequirementId.flutterSdk:
        if (_noEngine && !(_jobs[id]?.isRunning ?? false)) {
          return const Requirement(
            id: RequirementId.flutterSdk,
            state: RequirementState.missing,
            detail: 'Installed after the engine.',
          );
        }
        return _area(id, [
          ReadinessArea.flutter,
          ReadinessArea.iosCompiler,
        ], RequirementState.missing);
      case RequirementId.xcodeSdk:
        if (_noEngine && !(_jobs[id]?.isRunning ?? false)) {
          return const Requirement(
            id: RequirementId.xcodeSdk,
            state: RequirementState.needsYou,
            detail: 'Choose the Xcode.xip file you downloaded.',
          );
        }
        return _area(
          id,
          [ReadinessArea.darwinSdk],
          RequirementState.needsYou,
          detailWhenMissing: 'Choose the Xcode.xip file you downloaded.',
        );
      case RequirementId.teamKey:
        final health = readiness.signing;
        final key = readiness.savedSignIn?.apiKey;
        if (_jobs[id]?.isRunning ?? false) {
          return Requirement(
            id: id,
            state: RequirementState.working,
            detail: 'Workingâ€¦',
          );
        }
        return switch (health.health) {
          Health.ok => Requirement(
            id: id,
            state: RequirementState.ready,
            detail: key?.keyId == null
                ? health.message
                : 'Team key ${key!.keyId} is saved and ready.',
          ),
          Health.checking => Requirement(
            id: id,
            state: RequirementState.checking,
          ),
          _ => Requirement(
            id: id,
            state: RequirementState.needsYou,
            detail: health.health == Health.unknown
                ? 'Enter the Issuer ID and choose the AuthKey_â€¦.p8 file.'
                : health.message,
          ),
        };
      case RequirementId.iphone:
        // Optional (owner 2026-11-12): only running on a device needs one;
        // App Store builds do not, so a missing iPhone never makes the
        // header say "Setup incomplete".
        final device = devices.selected;
        if (device != null) {
          return Requirement(
            id: id,
            optional: true,
            state: RequirementState.ready,
            detail: 'Found ${device.name}.',
          );
        }
        return Requirement(
          id: id,
          optional: true,
          state: devices.devices == null
              ? RequirementState.checking
              : RequirementState.needsYou,
          detail: devices.devices == null
              ? null
              : 'Only needed to run your app on a phone. Plug in the iPhone '
                    'and tap Trust.',
        );
      case RequirementId.project:
        final path = settings.projectPath;
        return Requirement(
          id: id,
          optional: true,
          state: path == null
              ? RequirementState.missing
              : RequirementState.ready,
          detail: path ?? 'No project chosen yet.',
        );
    }
  }

  Requirement _area(
    RequirementId id,
    List<ReadinessArea> areas,
    RequirementState whenMissing, {
    String? detailWhenMissing,
  }) {
    final job = _jobs[id];
    if (job != null && job.isRunning) {
      return Requirement(
        id: id,
        state: RequirementState.working,
        detail: 'Workingâ€¦',
      );
    }
    final healths = [for (final a in areas) readiness.area(a)];
    final failed = healths.where((h) => h.health == Health.failed).firstOrNull;
    if (failed != null) {
      return Requirement(
        id: id,
        state: whenMissing,
        detail: detailWhenMissing ?? failed.message,
      );
    }
    if (healths.any((h) => h.health == Health.checking)) {
      return Requirement(id: id, state: RequirementState.checking);
    }
    if (healths.every((h) => h.health == Health.ok)) {
      return Requirement(
        id: id,
        state: RequirementState.ready,
        detail: healths.first.message,
      );
    }
    final warned = healths.where((h) => h.health == Health.warning).firstOrNull;
    if (warned != null) {
      return Requirement(
        id: id,
        state: whenMissing,
        detail: detailWhenMissing ?? warned.message,
      );
    }
    return Requirement(id: id, state: RequirementState.checking);
  }

  List<Requirement> get rows => [
    for (final id in RequirementId.values) row(id),
  ];

  List<Requirement> get requiredRows => [
    for (final r in rows)
      if (!r.optional) r,
  ];

  int get readyCount => requiredRows.where((r) => r.ready).length;
  int get totalRequired => requiredRows.length;

  /// Every required row is ready.
  bool get allRequiredReady => requiredRows.every((r) => r.ready);

  /// Unknown checks and running work do not require interrupting the user.
  bool get needsAttention => requiredRows.any(
    (r) => switch (r.state) {
      RequirementState.missing ||
      RequirementState.needsYou ||
      RequirementState.failed => true,
      _ => false,
    },
  );

  /// Something required is missing or needs the user, and nothing is still
  /// being checked (the "Setup incomplete" chip).
  bool get incomplete =>
      !readiness.checking &&
      requiredRows.any(
        (r) =>
            r.state == RequirementState.missing ||
            r.state == RequirementState.needsYou ||
            r.state == RequirementState.failed,
      );

  // ----- Actions -------------------------------------------------------------

  Future<void> recheck() async {
    unawaited(devices.refresh());
    unawaited(readiness.readVersion());
    final job = readiness.runDoctor();
    await job.done;
  }

  /// The xcross file chosen by hand (Requirements or Settings), or null when
  /// the app uses its own (the default) or runs xcross from source.
  String? get chosenEngine {
    final invocation = settings.invocation;
    if (invocation.isDefault || invocation.prefixArguments.isNotEmpty) {
      return null;
    }
    return invocation.executable;
  }

  /// Uses the xcross file at [path] (null or blank: the engine the app
  /// installs), then reads which engine it is and runs the checks again.
  Future<void> useEngineAt(String? path) async {
    final chosen = path?.trim() ?? '';
    engineError = null;
    await settings.update(
      (s) => s.invocation = chosen.isEmpty
          ? const XcrossInvocation.binary()
          : XcrossInvocation.binary(chosen),
    );
    await readiness.readVersion(again: true);
    if (!_disposed) _recheckSoon();
  }

  /// Downloads, checks and installs the engine, then re-reads everything.
  /// [localArchive] is the developer override.
  Future<bool> installEngine({File? localArchive}) async {
    final installer = engine;
    if (installer == null || engineBusy) return false;
    engineBusy = true;
    engineError = null;
    engineStep = null;
    engineFraction = null;
    // The engine in use is one the app may not use, or does not start
    // (picked by hand: the original xcross, an old build, a moved file):
    // installing means "use the app's".
    final replaceChoice =
        readiness.engineProblem != null ||
        (readiness.cliVersion == null && chosenEngine != null);
    notifyListeners();
    // The device watch keeps xcross open; Windows cannot replace an open file.
    final watched = await devices.pauseWatch();
    var installed = false;
    try {
      final result = await installer.install(
        localArchive: localArchive,
        progress: (step, fraction) {
          engineStep = step;
          engineFraction = fraction;
          notifyListeners();
        },
      );
      engineBusy = false;
      engineUpdate = localArchive == null
          ? EngineUpdateStatus.upToDate
          : EngineUpdateStatus.unknown;
      engineUpdateFailed = false;
      await settings.update((s) {
        s.managedXcross = result.executable;
        if (replaceChoice) s.invocation = const XcrossInvocation.binary();
      });
      installed = true;
      await readiness.readVersion();
      await readiness.runDoctor().done;
      return true;
    } on EngineInstallError catch (error) {
      engineError = error.message;
      return false;
    } on Object catch (error) {
      engineError = 'xcross could not be installed: $error';
      return false;
    } finally {
      engineBusy = false;
      engineStep = null;
      // The first install also starts the watch: without an engine the
      // earlier one ended at once and was never rescheduled.
      if (!_disposed) devices.resumeWatch(restart: watched || installed);
      notifyListeners();
    }
  }

  /// Deletes the managed install folder (nothing else).
  Future<void> removeEngine() async {
    engine?.remove();
    engineError = null;
    await settings.update((s) => s.managedXcross = null);
    await readiness.readVersion();
    notifyListeners();
  }

  /// Installs one host tool. On Windows `XCROSS_SETUP_ONLY=<tool>` limits the
  /// official direct installer to it; on Linux `setup --yes` installs the set.
  Future<bool> installHostTool(HostTool tool) async {
    if (_toolsRunning.contains(tool)) return false;
    _toolsRunning.add(tool);
    notifyListeners();
    final job = jobs.run(
      'Install ${tool.label}',
      windows ? XcrossCommands.setupDirect() : XcrossCommands.setup(yes: true),
      environment: windows ? {'XCROSS_SETUP_ONLY': tool.setupKey} : const {},
    );
    _jobs[RequirementId.hostTools] = job;
    final status = await job.done;
    _toolsRunning.remove(tool);
    if (!_disposed) await readiness.runDoctor().done;
    notifyListeners();
    return status == JobStatus.succeeded;
  }

  /// `flutter sdk auto --yes`: a Flutter version with an iOS compiler.
  Future<bool> fixFlutterSdk() => _run(
    RequirementId.flutterSdk,
    'Set up Flutter for iPhone builds',
    XcrossCommands.flutterSdkAuto(),
    structured: true,
  );

  Future<bool> installXcodeSdk(String xip) => _run(
    RequirementId.xcodeSdk,
    'SDK install',
    XcrossCommands.sdkInstall(xip),
  );

  Future<bool> removeXcodeSdk() =>
      _run(RequirementId.xcodeSdk, 'SDK remove', XcrossCommands.sdkClean());

  Future<bool> removeTeamKey() => _run(
    RequirementId.teamKey,
    'Remove team key',
    XcrossCommands.authClean(),
  );

  Future<bool> _run(
    RequirementId id,
    String title,
    List<String> command, {
    bool structured = false,
  }) async {
    final job = jobs.run(title, command, structured: structured);
    _jobs[id] = job;
    notifyListeners();
    final status = await job.done;
    if (!_disposed) await readiness.runDoctor().done;
    notifyListeners();
    return status == JobStatus.succeeded;
  }
}
