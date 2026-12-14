import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../cli/xcross_commands.dart';
import '../engine/engine_installer.dart';
import '../product.dart';
import '../reports/error_reporter.dart';
import '../state/job.dart';
import '../state/requirements.dart';
import '../toolchain/toolchain_lock.dart';
import 'downloader.dart';
import 'installer_logs.dart';
import 'installer_runner.dart';
import 'setup_tools.dart';
import 'tool_probe.dart';
// each vendor file itself (progress, resume, cancel), checks its SHA-256 or
// publisher signature, then runs the installers one at a time. The installers
// that need administrator rights run together behind one Windows prompt.

/// What one run of [SetupController.installSelected] did.
class SetupRunResult {
  const SetupRunResult({
    this.installed = const [],
    this.failed = const [],
    this.cancelled = false,
    this.restartNeeded = false,
  });

  final List<SetupToolId> installed;
  final List<SetupToolId> failed;
  final bool cancelled;

  /// An installer asked for a Windows restart to finish.
  final bool restartNeeded;
}

/// Runs one command and returns its exit code and output (pip). Faked in
/// tests.
typedef SetupCommand = Future<(int, String)> Function(
  String executable,
  List<String> arguments,
);

class SetupController extends ChangeNotifier {
  SetupController({
    required this.requirements,
    required this.jobs,
    required this.workDirectory,
    ToolchainLock? lock,
    this.probe,
    Downloader? downloader,
    this.runner,
    SetupCommand? command,
    this.reports,
    Map<String, String>? environment,
    bool? windows,
    bool? arm64,
    this.browserDownloads,
  }) : lock = lock ?? ToolchainLock.current,
       downloader = downloader ?? IoDownloader(),
       _command = command ?? _runCommand,
       environment = environment ?? Platform.environment,
       windows = windows ?? Platform.isWindows,
       arm64 = arm64 ?? Abi.current() == Abi.windowsArm64 {
    requirements.addListener(_requirementsChanged);
  }

  final RequirementsController requirements;
  final JobCenter jobs;

  /// Where downloads are kept until their installer has run.
  final String workDirectory;

  /// The pinned versions and downloads (spec 038, 045).
  final ToolchainLock lock;

  /// Null on hosts where Studio does not look for tools itself (Linux, tests
  /// that do not need it): only the engine and Flutter rows are filled.
  final ToolProbe? probe;
  final Downloader downloader;

  /// Null where Studio does not run installers (Linux).
  final InstallerRunner? runner;
  final SetupCommand _command;
  final ErrorReporter? reports;
  final Map<String, String> environment;
  final bool windows;
  final bool arm64;

  /// Finds the user's Downloads folder, where a browser saves an installer
  /// the user downloads themselves. Null: Studio does not look there (tests).
  final Future<String?> Function()? browserDownloads;

  static Future<(int, String)> _runCommand(
    String executable,
    List<String> arguments,
  ) async {
    try {
      final result = await Process.run(executable, arguments);
      return (result.exitCode, '${result.stdout}\n${result.stderr}');
    } on Object catch (error) {
      return (-1, '$error');
    }
  }

  /// The rows, in install order.
  List<SetupToolId> get tools =>
      windows ? SetupToolId.windows : SetupToolId.linux;

  ToolPin? pinOf(SetupToolId id) => lock.pin(id.lockId);

  final Map<SetupToolId, ToolStatus> _status = {};
  final Map<SetupToolId, List<String>> _logs = {};

  /// Where the last check found each tool's program (`git.exe`, `clang.exe`).
  final Map<SetupToolId, String> _foundPaths = {};
  final Set<SetupToolId> selected = {};

  /// The user changed the selection, so a refresh keeps it.
  bool _touched = false;

  bool running = false;
  bool checking = false;
  bool _disposed = false;
  CancelToken? _cancel;

  /// What the last run did (shown under the list).
  SetupRunResult? lastRun;

  /// Free bytes on the drive that holds [workDirectory], when known.
  int? freeBytes;

  /// Tools the user downloads in the browser: Install uses the file they
  /// saved and never downloads it.
  final Set<SetupToolId> _manual = {};

  /// Installer files already on this PC, by tool (Studio's download folder
  /// or the user's Downloads folder).
  final Map<SetupToolId, File> _localFiles = {};

  /// The user's Downloads folder, once looked up.
  String? browserFolder;

  /// Each tool's log (download, check, installer exit code).
  List<String> logOf(SetupToolId id) => _logs[id] ?? const [];

  void _log(SetupToolId id, String line) {
    (_logs[id] ??= []).add(line);
  }

  @override
  void dispose() {
    _disposed = true;
    requirements.removeListener(_requirementsChanged);
    _cancel?.cancel();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  void _requirementsChanged() {
    if (!_touched && !running) _defaultSelection();
    notifyListeners();
  }

  // ----- Status --------------------------------------------------------------

  /// The row of [id] as shown now.
  ToolStatus status(SetupToolId id) {
    final own = _status[id];
    // The engine, Flutter and the Linux set come from the engine's own
    // checks; a run's state shows while it runs, and a failure until the
    // checks say the tool is there after all.
    final derived = switch (id) {
      SetupToolId.engine => _engineStatus(),
      SetupToolId.flutter => _flutterStatus(),
      SetupToolId.hostSet => _hostSetStatus(),
      _ => null,
    };
    if (derived == null) return own ?? ToolStatus.unknown;
    if (own == null) return derived;
    if (own.busy || running) return own;
    // A failed or stopped run keeps its reason and Retry until the next
    // install or "Check again", even when an older copy still works.
    if (own.phase == ToolPhase.failed || own.phase == ToolPhase.cancelled) {
      return own.copyWith(version: derived.version);
    }
    return derived;
  }

  ToolStatus _engineStatus() {
    final row = requirements.row(RequirementId.engine);
    final version = requirements.readiness.cliVersion;
    return switch (row.state) {
      RequirementState.ready => ToolStatus(
        ToolPhase.installed,
        version: version,
      ),
      RequirementState.needsYou => ToolStatus(
        ToolPhase.different,
        version: version,
        detail: 'A newer engine with build fixes is ready.',
      ),
      RequirementState.working => ToolStatus(
        ToolPhase.installing,
        detail: 'Installing the engineâ€¦',
        received: requirements.engineFraction == null
            ? null
            : (requirements.engineFraction! * 1000).round(),
        total: requirements.engineFraction == null ? null : 1000,
      ),
      RequirementState.failed => ToolStatus(
        ToolPhase.failed,
        version: version,
        detail: row.detail,
      ),
      RequirementState.checking => const ToolStatus(ToolPhase.checking),
      RequirementState.missing => const ToolStatus(
        ToolPhase.missing,
        detail: 'Not installed yet.',
      ),
    };
  }

  ToolStatus _flutterStatus() {
    final engine = requirements.row(RequirementId.engine);
    if (!engine.ready && engine.state != RequirementState.needsYou) {
      return const ToolStatus(
        ToolPhase.missing,
        detail: 'Installed after the engine.',
      );
    }
    final row = requirements.row(RequirementId.flutterSdk);
    return switch (row.state) {
      RequirementState.ready => ToolStatus(
        ToolPhase.installed,
        version: _flutterVersionIn(row.detail),
        detail: row.detail,
      ),
      RequirementState.working => const ToolStatus(ToolPhase.installing),
      RequirementState.checking => const ToolStatus(ToolPhase.checking),
      _ => ToolStatus(ToolPhase.missing, detail: row.detail),
    };
  }

  static String? _flutterVersionIn(String? text) => text == null
      ? null
      : RegExp(r'(\d+\.\d+\.\d+)').firstMatch(text)?.group(1);

  ToolStatus _hostSetStatus() {
    final row = requirements.row(RequirementId.hostTools);
    return switch (row.state) {
      RequirementState.ready => const ToolStatus(ToolPhase.installed),
      RequirementState.checking => const ToolStatus(ToolPhase.checking),
      RequirementState.working => const ToolStatus(ToolPhase.installing),
      _ => ToolStatus(ToolPhase.missing, detail: row.detail),
    };
  }

  /// The tool can be ticked for installing now.
  bool selectable(SetupToolId id) {
    if (running) return false;
    if (!_installable(id)) return false;
    final s = status(id);
    return switch (s.phase) {
      ToolPhase.missing ||
      ToolPhase.different ||
      ToolPhase.failed ||
      ToolPhase.cancelled ||
      ToolPhase.unknown => true,
      _ => false,
    };
  }

  /// Studio can install [id] on this PC (Reinstall and Update buttons).
  bool canInstall(SetupToolId id) => _installable(id);

  /// Uses the xcross file at [path] (blank: the engine Studio installs).
  Future<void> useEngineAt(String? path) async {
    _status.remove(SetupToolId.engine);
    await requirements.useEngineAt(path);
    notifyListeners();
  }

  /// Deletes the engine folder Studio installed and takes it off PATH.
  Future<void> removeEngine() async {
    final exe = requirements.engine?.executable;
    await requirements.removeEngine();
    _status.remove(SetupToolId.engine);
    if (exe != null && windows) {
      try {
        await runner?.removeFromUserPath([p.dirname(exe)]);
      } on Object {
        // PATH is a convenience; the folder is gone either way.
      }
    }
    notifyListeners();
  }

  /// Studio can install it on this PC.
  bool _installable(SetupToolId id) => switch (id) {
    SetupToolId.engine => requirements.engine != null,
    SetupToolId.flutter => pinOf(id)?.version != null,
    SetupToolId.hostSet => !windows,
    SetupToolId.pymobiledevice3 => windows && pinOf(id)?.version != null,
    _ =>
      windows &&
          runner != null &&
          (pinOf(id)?.download(arm64: arm64)?.verifiable ?? false),
  };

  /// Download size in bytes of [id], when known.
  int? sizeOf(SetupToolId id) {
    final pin = pinOf(id);
    return pin?.download(arm64: arm64)?.size ?? pin?.size;
  }

  /// Bytes the selected tools download.
  int get selectedBytes =>
      [for (final id in selected) sizeOf(id) ?? 0].fold(0, (a, b) => a + b);

  /// Estimated bytes required to download, extract, and install the selected tools,
  /// including temporary workspace overhead.
  int get requiredBytes {
    var bytes = selectedBytes;
    for (final id in selected) {
      bytes += switch (id) {
        SetupToolId.vs => 5000000000,
        SetupToolId.swift => 5000000000,
        SetupToolId.llvm => 2500000000,
        SetupToolId.flutter => 2000000000,
        _ => 500000000,
      };
    }
    // Buffer for temporary extraction files in %TEMP%
    return bytes + 2000000000;
  }

  bool get anySelected => selected.isNotEmpty;

  /// Something required still needs installing.
  bool get anyMissing => tools.any((id) {
    final s = status(id);
    return s.phase == ToolPhase.missing || s.phase == ToolPhase.failed;
  });

  void toggle(SetupToolId id, bool on) {
    if (running) return;
    _touched = true;
    if (on && selectable(id)) {
      selected.add(id);
      // What a tool needs comes with it.
      if (id == SetupToolId.flutter) {
        if (selectable(SetupToolId.engine)) selected.add(SetupToolId.engine);
        // The engine downloads Flutter with Git.
        if (!status(SetupToolId.git).present && selectable(SetupToolId.git)) {
          selected.add(SetupToolId.git);
        }
      }
      if (id == SetupToolId.pymobiledevice3 &&
          status(SetupToolId.python).phase != ToolPhase.installed &&
          status(SetupToolId.python).phase != ToolPhase.different &&
          selectable(SetupToolId.python)) {
        selected.add(SetupToolId.python);
      }
    } else {
      selected.remove(id);
    }
    notifyListeners();
  }

  /// Ticks every tool that is missing or failed (not the ones that are only
  /// a different version, and not one the user unticked).
  void _defaultSelection() {
    selected
      ..clear()
      ..addAll([
        for (final id in tools)
          if (selectable(id) &&
              (status(id).phase == ToolPhase.missing ||
                  status(id).phase == ToolPhase.failed ||
                  (id == SetupToolId.engine &&
                      status(id).phase == ToolPhase.different)))
            id,
      ]);
  }

  /// Looks for every tool again (and the free disk space). [clearFailures]
  /// ("Check again") also forgets the last run's failures.
  Future<void> refresh({bool clearFailures = false}) async {
    if (checking) return;
    if (clearFailures && !running) {
      _status.removeWhere(
        (_, s) => s.phase == ToolPhase.failed || s.phase == ToolPhase.cancelled,
      );
    }
    checking = true;
    notifyListeners();
    final probe = this.probe;
    if (probe != null) {
      await Future.wait([
        for (final id in tools)
          if (id != SetupToolId.engine &&
              id != SetupToolId.flutter &&
              id != SetupToolId.hostSet)
            _probe(probe, id),
      ]);
    }
    try {
      freeBytes = await runner?.freeSpace(workDirectory);
    } on Object {
      freeBytes = null;
    }
    await lookForFiles();
    checking = false;
    if (!_touched && !running) _defaultSelection();
    notifyListeners();
  }

  Future<void> _probe(ToolProbe probe, SetupToolId id) async {
    final before = _status[id];
    if (before?.busy ?? false) return;
    final failed =
        before?.phase == ToolPhase.failed ||
        before?.phase == ToolPhase.cancelled;
    if (!failed) {
      _status[id] = const ToolStatus(ToolPhase.checking);
      notifyListeners();
    }
    ToolFinding finding;
    try {
      finding = await probe.find(id);
    } on Object catch (error) {
      finding = ToolFinding.missing('Could not check: $error');
    }
    if (finding.found && finding.path != null) {
      _foundPaths[id] = finding.path!;
    } else {
      _foundPaths.remove(id);
    }
    // A failure keeps its reason (and Retry) until the tool is found.
    if (failed && !finding.found) return;
    _status[id] = _fromFinding(id, finding);
    notifyListeners();
  }

  ToolStatus _fromFinding(SetupToolId id, ToolFinding finding) {
    if (!finding.found) {
      return ToolStatus(
        ToolPhase.missing,
        detail: finding.detail ?? 'Not installed.',
      );
    }
    final pinned = pinOf(id)?.version;
    if (pinned == null || finding.version == null) {
      return ToolStatus(ToolPhase.installed, version: finding.version);
    }
    if (finding.version == pinned) {
      return ToolStatus(ToolPhase.installed, version: finding.version);
    }
    return ToolStatus(
      ToolPhase.different,
      version: finding.version,
      detail: 'Works. The tested version is $pinned.',
    );
  }

  // ----- Download it yourself ------------------------------------------------
  //
  // For slow or unstable connections: the user downloads an installer in the
  // browser (which can resume) and Studio checks and installs that file, or
  // the user installs the tool outside Studio and points it at the folder.

  /// The installer's download link for [id] on this PC, when Studio has one.
  String? downloadUrl(SetupToolId id) =>
      windows ? pinOf(id)?.download(arm64: arm64)?.url : null;

  /// The installer's file name, as the browser saves it.
  String? downloadFileName(SetupToolId id) {
    final url = downloadUrl(id);
    return url == null ? null : p.basename(Uri.parse(url).path);
  }

  /// The user can download [id]'s installer in the browser.
  bool canDownloadManually(SetupToolId id) => downloadUrl(id) != null;

  /// Studio's folder for [id]'s installer; a file put here is used as it is.
  String downloadFolder(SetupToolId id) => p.join(workDirectory, id.name);

  /// [downloadFolder], created so it can be opened.
  String prepareDownloadFolder(SetupToolId id) {
    final folder = downloadFolder(id);
    try {
      Directory(folder).createSync(recursive: true);
    } on FileSystemException {
      // Opening it then says why.
    }
    return folder;
  }

  /// The user downloads [id] in the browser.
  bool isManual(SetupToolId id) => _manual.contains(id);

  /// Switches [id] between Studio's download and the user's own.
  void setManual(SetupToolId id, bool on) {
    if (running || !canDownloadManually(id)) return;
    if (on) {
      _manual.add(id);
      unawaited(lookForFiles());
    } else {
      _manual.remove(id);
    }
    notifyListeners();
  }

  /// The installer for [id] found on this PC by the last [lookForFiles].
  File? localInstaller(SetupToolId id) => _localFiles[id];

  /// Looks for installers the user downloaded (Studio's folder, then the
  /// Downloads folder).
  Future<void> lookForFiles() async {
    if (!tools.any(canDownloadManually)) return;
    final browser = await _browserFolderNow();
    for (final id in tools) {
      final name = downloadFileName(id);
      final file = name == null ? null : _savedFile(id, name, browser);
      if (file == null) {
        _localFiles.remove(id);
      } else {
        _localFiles[id] = file;
      }
    }
    notifyListeners();
  }

  Future<String?> _browserFolderNow() async {
    if (browserFolder != null || browserDownloads == null) return browserFolder;
    try {
      browserFolder = await browserDownloads!();
    } on Object {
      browserFolder = null;
    }
    return browserFolder;
  }

  File? _savedFile(SetupToolId id, String name, String? browser) {
    final own = File(p.join(downloadFolder(id), name));
    if (own.existsSync()) return own;
    return browser == null ? null : newestCopy(browser, name);
  }

  /// [name] in [folder], or a copy the browser renamed (`name (1).exe`),
  /// newest first. Unfinished downloads (`.crdownload`, `.part`) do not
  /// match. Never throws.
  static File? newestCopy(String folder, String name) {
    final extension = RegExp.escape(p.extension(name));
    final stem = RegExp.escape(p.basenameWithoutExtension(name));
    final pattern = RegExp(
      '^$stem(?: \\(\\d+\\))?$extension\$',
      caseSensitive: false,
    );
    try {
      final dir = Directory(folder);
      if (!dir.existsSync()) return null;
      final found = [
        for (final entity in dir.listSync(followLinks: false))
          if (entity is File && pattern.hasMatch(p.basename(entity.path)))
            entity,
      ];
      if (found.isEmpty) return null;
      found.sort(
        (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
      );
      return found.first;
    } on FileSystemException {
      return null;
    }
  }

  /// The programs that show a folder holds [id], for a tool the user
  /// installed in a folder of their own. Empty: Studio finds it another way.
  static List<String> programsOf(SetupToolId id) => switch (id) {
    SetupToolId.swift => const ['swift.exe'],
    SetupToolId.llvm => const ['clang.exe', 'ld64.lld.exe'],
    SetupToolId.python => const ['python.exe'],
    SetupToolId.git => const ['git.exe'],
    _ => const [],
  };

  /// Adds [folder] (where the user installed [id] themselves, or its `cmd`,
  /// `bin` or `usr\bin`) to the user's PATH, then looks for the tools again.
  /// Returns why it did not, or null.
  Future<String?> useFolder(SetupToolId id, String folder) async {
    final programs = programsOf(id);
    final runner = this.runner;
    if (programs.isEmpty || runner == null) {
      return '$productName finds this tool by itself.';
    }
    // Git's `cmd` comes before its `bin`, which would also put its bash and
    // sh on PATH.
    final hit =
        [
              folder,
              p.join(folder, 'cmd'),
              p.join(folder, 'bin'),
              p.join(folder, 'usr', 'bin'),
            ]
            .where(
              (dir) => programs.every(
                (name) => File(p.join(dir, name)).existsSync(),
              ),
            )
            .firstOrNull;
    if (hit == null) {
      return 'This folder has no ${programs.join(' and ')}. Choose the folder '
          'that has ${programs.first} in it.';
    }
    try {
      await runner.addToUserPath([hit]);
    } on Object catch (error) {
      return 'The folder could not be added to PATH: $error';
    }
    _log(id, 'Added to PATH: $hit');
    await refresh(clearFailures: true);
    // Another copy earlier on PATH (or in Program Files, for LLVM) still
    // wins: say so instead of looking as if nothing happened.
    final found = _foundPaths[id];
    if (found != null && !p.isWithin(hit, found)) {
      _log(id, 'Still found first: $found');
      return 'Added $hit to PATH, but $productName still finds '
          '${programs.first} in ${p.dirname(found)} first. To use the one '
          'you chose, uninstall that copy or take its folder off PATH, then '
          'click Check again.';
    }
    return null;
  }

  // ----- Already installed? Choose where -------------------------------------
  //
  // A tool that is on this PC but was not found: the row shows a folder field
  // (the engine: its file) and a hint that says what to choose, such as the
  // bin folder inside a Flutter SDK.

  /// The row of [id] shows "Already installed?": the tool is missing (or its
  /// install failed or stopped) and Studio can use a path the user chooses.
  bool canChoosePath(SetupToolId id) {
    if (running) return false;
    final phase = status(id).phase;
    if (phase != ToolPhase.missing &&
        phase != ToolPhase.failed &&
        phase != ToolPhase.cancelled) {
      return false;
    }
    return pathSupported(id);
  }

  /// Studio can use a path the user chooses for [id] (the row's
  /// "Already installed?" field, or "Changeâ€¦" when the tool is found).
  bool pathSupported(SetupToolId id) => switch (id) {
    SetupToolId.engine => true,
    // The engine records the folder (`xcross flutter sdk use <folder>`).
    SetupToolId.flutter => _engineUsable,
    _ => windows && runner != null && programsOf(id).isNotEmpty,
  };

  bool get _engineUsable {
    final row = requirements.row(RequirementId.engine);
    return row.ready || row.state == RequirementState.needsYou;
  }

  /// Uses the path the user chose for [id]: the engine's file, the Flutter
  /// SDK, or the folder of another tool. Returns why it did not, or null.
  Future<String?> useChosenPath(SetupToolId id, String path) async {
    final chosen = path.trim();
    if (chosen.isEmpty) return null;
    if (!p.isAbsolute(chosen)) {
      return 'Click Browseâ€¦ to choose it, or type its full path '
          '(starting with ${windows ? r'C:\' : '/'}).';
    }
    switch (id) {
      case SetupToolId.engine:
        if (!File(chosen).existsSync()) {
          return 'There is no file at $chosen. Choose '
              '${windows ? 'xcross.exe' : 'xcross'} itself, not its folder.';
        }
        await useEngineAt(chosen);
        return null;
      case SetupToolId.flutter:
        return useFlutterFolder(chosen);
      default:
        return useFolder(id, chosen);
    }
  }

  /// The Flutter SDK for a folder the user chose: that folder, the SDK
  /// around it when they chose its `bin`, or a `flutter` folder inside it.
  /// Null when none of them has `bin/flutter` (and `bin\flutter.bat` on
  /// Windows).
  static String? flutterRootOf(String folder, {required bool windows}) {
    final clean = folder.replaceFirst(RegExp(r'[\\/]+$'), '');
    if (clean.isEmpty) return null;
    final candidates = [
      if (p.basename(clean).toLowerCase() == 'bin') p.dirname(clean),
      clean,
      p.join(clean, 'flutter'),
    ];
    for (final root in candidates) {
      final bin = p.join(root, 'bin');
      if (!File(p.join(bin, 'flutter')).existsSync()) continue;
      if (windows && !File(p.join(bin, 'flutter.bat')).existsSync()) continue;
      return root;
    }
    return null;
  }

  /// iOS builds use the user's own Flutter SDK at [folder] (its `bin`, or
  /// the SDK folder). Returns why not, or null.
  Future<String?> useFlutterFolder(String folder) async {
    const id = SetupToolId.flutter;
    final root = flutterRootOf(folder, windows: windows);
    if (root == null) {
      final launcher = windows ? 'flutter.bat' : 'flutter';
      return 'This is not a Flutter SDK folder: it has no $launcher. Choose '
          'the bin folder inside your Flutter SDK (the one that has '
          '$launcher).';
    }
    if (!_engineUsable) {
      return 'The engine is needed first. Install it above, then choose the '
          'folder again.';
    }
    final job = jobs.run(
      'Use my Flutter',
      XcrossCommands.flutterSdkUseFolder(root),
      structured: true,
    );
    final result = await job.done;
    for (final line in job.lines) {
      _log(id, line.text);
    }
    if (result != JobStatus.succeeded) {
      final error = job.issues
          .where((l) => l.text.startsWith('error'))
          .firstOrNull;
      return error?.text ?? 'xcross could not use the Flutter in $root.';
    }
    _log(id, 'iOS builds use the Flutter SDK in $root.');
    // The engine's checks decide the row from now on.
    _status.remove(id);
    if (!_disposed) await requirements.recheck();
    notifyListeners();
    return null;
  }

  // ----- Installing ----------------------------------------------------------

  /// Installs [id] alone (the row's Install, Update or Reinstall button).
  Future<SetupRunResult> installOne(SetupToolId id) {
    if (running || !_installable(id)) {
      return Future.value(const SetupRunResult());
    }
    selected
      ..clear()
      ..add(id);
    _touched = true;
    return installSelected();
  }

  /// Stops the downloads; an installer already running finishes first.
  void cancel() {
    _cancel?.cancel();
    notifyListeners();
  }

  bool get cancelling => _cancel?.cancelled ?? false;

  Future<void> _installQueue = Future.value();

  /// Runs [action] after every installer queued before it: Windows Installer
  /// runs one install at a time.
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _installQueue.then((_) => action());
    _installQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _set(SetupToolId id, ToolStatus status) {
    _status[id] = status;
    notifyListeners();
  }

  /// Installs every selected tool. Returns what happened.
  Future<SetupRunResult> installSelected() async {
    if (running || selected.isEmpty) return const SetupRunResult();
    final plan = [
      for (final id in tools)
        if (selected.contains(id) && _installable(id)) id,
    ];
    if (plan.isEmpty) return const SetupRunResult();
    final free = freeBytes;
    final needed = requiredBytes;
    if (free != null && free < needed) {
      final drive = Platform.environment['SystemDrive'] ?? 'C:';
      final message =
          'The disk does not have enough free space. Free up space on '
          'drive $drive (need about ${formatBytes(needed)}, but only '
          '${formatBytes(free)} is free), then click Install again.';
      final runResult = SetupRunResult(failed: plan);
      lastRun = runResult;
      for (final id in plan) {
        _set(id, ToolStatus(ToolPhase.failed, detail: message));
      }
      return runResult;
    }
    running = true;
    lastRun = null;
    final cancel = _cancel = CancelToken();
    final installed = <SetupToolId>[];
    final failed = <SetupToolId>[];
    var restart = false;
    for (final id in plan) {
      _logs[id] = [];
      _status[id] = const ToolStatus(ToolPhase.waiting, detail: 'Waitingâ€¦');
    }
    notifyListeners();

    // Flutter waits for Git when Git installs in this run.
    final gitDone = Completer<bool>();

    void done(SetupToolId id, bool ok, {String? detail, String? version}) {
      if (id == SetupToolId.git && !gitDone.isCompleted) gitDone.complete(ok);
      if (ok) {
        installed.add(id);
        _status[id] = ToolStatus(
          ToolPhase.installed,
          version: version ?? pinOf(id)?.version,
          detail: detail,
        );
      } else if (cancel.cancelled &&
          !(_status[id]?.phase == ToolPhase.failed)) {
        _status[id] = const ToolStatus(ToolPhase.cancelled, detail: 'Stopped.');
      } else {
        failed.add(id);
      }
      notifyListeners();
    }

    void fail(SetupToolId id, String step, String message) {
      _log(id, 'error: $message');
      _set(id, ToolStatus(ToolPhase.failed, detail: message));
      reports?.setupFailed(
        tool: pinOf(id)?.name ?? id.name,
        step: step,
        message: message,
        log: logOf(id),
      );
    }

    // 1. The engine installs itself (download, SHA-256, unpack).
    final Future<bool> engineDone = plan.contains(SetupToolId.engine)
        ? () async {
            final update =
                requirements.row(RequirementId.engine).state ==
                RequirementState.needsYou;
            _set(
              SetupToolId.engine,
              const ToolStatus(ToolPhase.downloading, detail: 'Downloadingâ€¦'),
            );
            void mirror() {
              if (_status[SetupToolId.engine]?.phase == ToolPhase.failed) {
                return;
              }
              final step = requirements.engineStep;
              final fraction = requirements.engineFraction;
              _status[SetupToolId.engine] = ToolStatus(
                step == EngineInstallStep.download
                    ? ToolPhase.downloading
                    : step == EngineInstallStep.verify
                    ? ToolPhase.verifying
                    : ToolPhase.installing,
                detail: switch (step) {
                  EngineInstallStep.download => 'Downloadingâ€¦',
                  EngineInstallStep.verify => 'Checking SHA-256â€¦',
                  _ => 'Installingâ€¦',
                },
                received: fraction == null ? null : (fraction * 1000).round(),
                total: fraction == null ? null : 1000,
              );
            }

            requirements.addListener(mirror);
            final ok = update
                ? await requirements.updateEngine()
                : await requirements.installEngine();
            requirements.removeListener(mirror);
            if (ok) {
              _log(
                SetupToolId.engine,
                'Installed ${requirements.readiness.cliVersion ?? 'the engine'}.',
              );
              done(
                SetupToolId.engine,
                true,
                version: requirements.readiness.cliVersion,
              );
              // D5: `xcross` works in any terminal too.
              final exe = requirements.engine?.executable;
              if (exe != null && windows) {
                await _addPath([p.dirname(exe)]);
              }
            } else {
              fail(
                SetupToolId.engine,
                'install',
                requirements.engineError ?? 'The engine was not installed.',
              );
              done(SetupToolId.engine, false);
            }
            return ok;
          }()
        : Future.value(
            requirements.row(RequirementId.engine).ready ||
                requirements.row(RequirementId.engine).state ==
                    RequirementState.needsYou,
          );

    // 2. Vendor downloads, two at a time: the admin ones first, so the one
    // Windows prompt comes as early as it can.
    final downloads = <SetupToolId, Future<File?>>{};
    final order = [
      SetupToolId.vs,
      SetupToolId.llvm,
      SetupToolId.git,
      SetupToolId.python,
      SetupToolId.swift,
    ].where(plan.contains).toList();
    final slots = _Slots(2);
    for (final id in order) {
      downloads[id] = slots.run(() => _download(id, cancel, fail));
    }

    // 3. One administrator run for every admin installer.
    final admin = order.where((id) => pinOf(id)?.admin ?? false).toList();
    final adminDone = admin.isEmpty
        ? Future<void>.value()
        : () async {
            final files = <SetupToolId, File>{};
            for (final id in admin) {
              final file = await downloads[id]!;
              if (file != null) files[id] = file;
            }
            // A download that failed or stopped ends its row now, even when
            // the other admin installer goes on.
            for (final id in admin) {
              if (!files.containsKey(id)) done(id, false);
            }
            if (files.isEmpty || cancel.cancelled) {
              for (final id in files.keys) {
                done(id, false);
              }
              return;
            }
            await _serial(() async {
              if (cancel.cancelled) {
                for (final id in files.keys) {
                  done(id, false);
                }
                return;
              }
              for (final id in files.keys) {
                _log(id, 'Running the installer with administrator rightsâ€¦');
                _set(
                  id,
                  const ToolStatus(
                    ToolPhase.installing,
                    detail: 'Installingâ€¦ Windows asks for permission once.',
                  ),
                );
              }
              final logs = {for (final id in files.keys) id: _newLog(id)};
              final steps = [
                for (final MapEntry(key: id, value: file) in files.entries)
                  ElevatedStep(
                    id: id.name,
                    file: file,
                    arguments: _installerArguments(id, logs[id]),
                    sha256: await EngineInstaller.hashOf(file),
                  ),
              ];
              // The Visual Studio logs written from now on are this run's.
              final started = DateTime.now().subtract(
                const Duration(seconds: 5),
              );
              Map<String, int> codes;
              try {
                codes = await runner!.runElevated(
                  steps,
                  Directory(p.join(workDirectory, 'run')),
                );
              } on ElevationDeclined {
                for (final id in files.keys) {
                  fail(
                    id,
                    'administrator permission',
                    'Windows permission was not given, so nothing was '
                        'installed. Click Install again and choose Yes.',
                  );
                  done(id, false);
                }
                return;
              }
              for (final id in files.keys) {
                final code = codes[id.name] ?? -1;
                _log(id, 'Installer exit code: $code');
                if (installerOkCodes.contains(code)) {
                  if (code != 0) restart = true;
                  _deleteDownload(files[id]!);
                  _deleteLog(logs[id]);
                  done(
                    id,
                    true,
                    detail: code == 0 ? null : 'Restart Windows to finish.',
                  );
                } else {
                  final said = await _installerSaid(id, logs[id], started);
                  fail(id, 'installer', _exitMessage(id, code, said: said));
                  done(id, false);
                }
              }
            });
          }();

    // 4. The other installers, one at a time, as their downloads finish.
    final installs = <SetupToolId, Future<bool>>{};
    for (final id in order.where((id) => !admin.contains(id))) {
      installs[id] = () async {
        final file = await downloads[id]!;
        if (file == null) {
          done(id, false);
          return false;
        }
        return _serial(() async {
          if (cancel.cancelled) {
            done(id, false);
            return false;
          }
          _set(
            id,
            const ToolStatus(ToolPhase.installing, detail: 'Installingâ€¦'),
          );
          _log(id, 'Running the installerâ€¦');
          final log = _newLog(id);
          final started = DateTime.now().subtract(const Duration(seconds: 5));
          final code = await runner!.run(file, _installerArguments(id, log));
          _log(id, 'Installer exit code: $code');
          // 1638: this version is already installed.
          if (installerOkCodes.contains(code) || code == 1638) {
            if (code == 3010 || code == 1641) restart = true;
            _deleteDownload(file);
            _deleteLog(log);
            done(id, true);
            return true;
          }
          final said = await _installerSaid(id, log, started);
          fail(id, 'installer', _exitMessage(id, code, said: said));
          done(id, false);
          return false;
        });
      }();
    }

    // 5. pymobiledevice3 once Python is there.
    final pipDone = plan.contains(SetupToolId.pymobiledevice3)
        ? () async {
            final pythonOk = installs[SetupToolId.python] == null
                ? true
                : await installs[SetupToolId.python]!;
            if (cancel.cancelled) {
              done(SetupToolId.pymobiledevice3, false);
              return;
            }
            if (!pythonOk) {
              fail(
                SetupToolId.pymobiledevice3,
                'python',
                'Needs Python, which was not installed.',
              );
              done(SetupToolId.pymobiledevice3, false);
              return;
            }
            await _serial(() => _installPymobiledevice3(cancel, fail, done));
          }()
        : Future<void>.value();

    // An installer step that threw still ends Flutter's wait for Git.
    unawaited(
      Future.wait<Object?>([adminDone, ...installs.values])
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(() {
            if (!gitDone.isCompleted) gitDone.complete(false);
          }),
    );

    // 6. Flutter (Linux: the host set) once the engine is there, and Git
    // when it installs in this run.
    final afterEngine = () async {
      final engineOk = await engineDone;
      final gitOk = plan.contains(SetupToolId.git)
          ? await gitDone.future
          : true;
      for (final id in [SetupToolId.flutter, SetupToolId.hostSet]) {
        if (!plan.contains(id)) continue;
        if (cancel.cancelled) {
          done(id, false);
          continue;
        }
        if (!engineOk) {
          fail(id, 'engine', 'Needs the engine, which was not installed.');
          done(id, false);
          continue;
        }
        if (id == SetupToolId.flutter && !gitOk) {
          fail(
            id,
            'git',
            'Needs Git, which was not installed. Fix the Git row first, '
                'then click Install again.',
          );
          done(id, false);
          continue;
        }
        final ok = id == SetupToolId.flutter
            ? await _installFlutter(fail)
            : await _installHostSet(fail);
        done(id, ok);
      }
    }();

    await Future.wait<Object?>([
      engineDone,
      adminDone,
      ...installs.values,
      pipDone,
      afterEngine,
    ]);

    // LLVM's installer does not touch PATH; the engine finds it in Program
    // Files, and PATH makes clang usable in terminals too.
    if (installed.contains(SetupToolId.llvm)) {
      final root = environment['ProgramW6432'] ?? environment['ProgramFiles'];
      if (root != null) await _addPath([p.join(root, 'LLVM', 'bin')]);
    }

    final runResult = SetupRunResult(
      installed: installed,
      failed: failed,
      cancelled: cancel.cancelled,
      restartNeeded: restart,
    );
    lastRun = runResult;
    try {
      // Look again: the probes, then the engine's own checks.
      await refresh();
      if (installed.isNotEmpty && !_disposed) await requirements.recheck();
      for (final id in installed) {
        // The engine's own checks decide these rows from now on.
        if (id == SetupToolId.engine ||
            id == SetupToolId.flutter ||
            id == SetupToolId.hostSet) {
          _status.remove(id);
        }
      }
    } finally {
      running = false;
      _cancel = null;
      _touched = false;
      if (!_disposed) _defaultSelection();
      notifyListeners();
    }
    return runResult;
  }

  /// Where [id]'s installer writes its log this run (an old one is deleted
  /// first), or null when it takes no log argument.
  String? _newLog(SetupToolId id) {
    final kind = InstallerLog.ofMethod(pinOf(id)?.method);
    if (kind == null || kind.arguments('x').isEmpty) return null;
    final file = File(
      p.join(workDirectory, 'logs', '${id.name}-installer.log'),
    );
    try {
      file.parent.createSync(recursive: true);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      return null;
    }
    return file.path;
  }

  /// The lock's arguments for [id], plus the ones that write [log].
  List<String> _installerArguments(SetupToolId id, String? log) => [
    ...pinOf(id)!.argumentsFor(arm64: arm64),
    if (log != null)
      ...?InstallerLog.ofMethod(pinOf(id)?.method)?.arguments(log),
  ];

  void _deleteLog(String? log) {
    if (log == null) return;
    try {
      final file = File(log);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // The next run deletes it before writing a new one.
    }
  }

  /// After [id]'s installer failed: puts the error lines of its own log
  /// ([log], or Visual Studio's in %TEMP% since [since]) in the row's log
  /// (and so the report), and returns the one line that best says why.
  Future<String?> _installerSaid(
    SetupToolId id,
    String? log,
    DateTime since,
  ) async {
    final kind = InstallerLog.ofMethod(pinOf(id)?.method);
    if (kind == null) return null;
    List<String> errors;
    try {
      if (kind == InstallerLog.visualStudio) {
        final temp = environment['TEMP'] ?? environment['TMP'];
        errors = temp == null
            ? const []
            : await visualStudioLogErrors(temp, since);
      } else if (log != null && File(log).existsSync()) {
        errors = logErrors(kind, decodeLog(await File(log).readAsBytes()));
      } else {
        errors = const [];
      }
    } on Object {
      errors = const [];
    }
    if (errors.isEmpty) {
      _log(id, "The installer's log has no error lines.");
      return null;
    }
    _log(id, "From the installer's log:");
    for (final line in errors) {
      _log(id, '  $line');
    }
    if (log != null) _log(id, 'Full log: $log');
    return logHeadline(kind, errors);
  }

  String _exitMessage(SetupToolId id, int code, {String? said}) {
    final message = _exitWords(id, code);
    if (said == null) return message;
    final speaker =
        InstallerLog.ofMethod(pinOf(id)?.method)?.speaker ?? 'Its log';
    return '$message $speaker said: "$said"';
  }

  String _exitWords(SetupToolId id, int code) {
    final pin = pinOf(id);
    final name = pin?.name ?? id.name;
    // Installers also report a Windows error as an HRESULT: 0x8007xxxx, where
    // xxxx is the error number (-2147024784 = 0x80070070 = 112, disk full).
    final hresult = code & 0xFFFFFFFF;
    final error = (hresult >> 16) == 0x8007 ? hresult & 0xFFFF : code;
    final drive = Platform.environment['SystemDrive'] ?? 'C:';
    // The Visual Studio installer's own codes (Microsoft's "command-line
    // parameters" page lists them).
    if (id == SetupToolId.vs) {
      final words = switch (code) {
        1001 || 1003 || 8006 =>
          'Visual Studio Installer is already open, or Visual Studio is '
              'running. Close them, then click Install again.',
        5003 || -1073720687 =>
          'The Visual Studio installer could not download its files from '
              'Microsoft. Check the internet connection, then click Install '
              'again.',
        5004 => 'The $name installer was cancelled. Click Install again.',
        5007 || 8010 =>
          'This PC does not meet what $name needs (64-bit Windows 10 or 11 '
              'with its updates).',
        _ => null,
      };
      if (words != null) return '$words (code $code)';
    }
    return switch (error) {
      -2 =>
        'The downloaded file changed before it could run, so it was not run. '
            'Click Install again.',
      -1 => 'The installer could not be started.',
      // ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL.
      112 || 39 =>
        'The disk is full, so $name could not be installed. Free up space on '
            'drive $drive'
            '${pin?.installedSize == null ? '' : ' ($name needs ${pin!.installedSize}, plus room for temporary files)'}'
            ', then click Install again.',
      1223 =>
        'Windows permission was not given. Click Install again and choose Yes.',
      1602 => 'The $name installer was cancelled. Click Install again.',
      1603 =>
        (freeBytes != null && freeBytes! < 3000000000)
            ? 'The $name installer stopped (code 1603) because drive $drive is low on disk space. Free up space on drive $drive, restart Windows, and click Install again.'
            : 'The $name installer stopped with an error (code 1603). Restart '
                  'Windows, then click Install again. If it fails again, send the '
                  'report.',
      1618 =>
        'Another installation is running in Windows. Wait for it to finish, '
            'then click Install again.',
      _ =>
        'The $name installer stopped with code $code'
            '${code < 0 ? ' (0x${hresult.toRadixString(16).toUpperCase()})' : ''}.',
    };
  }

  Future<void> _addPath(List<String> directories) async {
    try {
      await runner?.addToUserPath(directories);
    } on Object {
      // PATH is a convenience for terminals; Studio's own jobs do not need it.
    }
  }

  void _deleteDownload(File file) {
    // A file the user downloaded themselves (Downloads folder) stays theirs.
    if (!p.isWithin(workDirectory, file.path)) return;
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // A scanner may still hold it; the next run reuses or replaces it.
    }
  }

  /// Downloads and checks [id]'s installer. Null when it failed or was
  /// stopped (the row says which).
  Future<File?> _download(
    SetupToolId id,
    CancelToken cancel,
    void Function(SetupToolId, String, String) fail,
  ) async {
    final pin = pinOf(id)!;
    final source = pin.download(arm64: arm64)!;
    final name = p.basename(Uri.parse(source.url).path);
    var file = File(p.join(workDirectory, id.name, name));
    if (cancel.cancelled) return null;
    final meter = SpeedMeter();
    var downloaded = false;
    // A file that is there but does not pass its check (said when the user
    // downloads it themselves).
    File? rejected;
    // A complete, checked file from an earlier run, or one the user put in
    // Studio's folder, is used as it is.
    if (file.existsSync()) {
      if (await _verified(id, file, source, quiet: true)) {
        downloaded = true;
        _log(
          id,
          'Using the file already in ${p.dirname(file.path)}: ${p.basename(file.path)}',
        );
      } else {
        rejected = file;
      }
    }
    // Then one the user downloaded in the browser. It is used where it is
    // and never deleted.
    if (!downloaded) {
      final browser = await _browserFolderNow();
      final saved = browser == null ? null : newestCopy(browser, name);
      if (saved != null) {
        if (await _verified(id, saved, source, quiet: true)) {
          file = saved;
          downloaded = true;
          _log(id, 'Using the file you downloaded: ${saved.path}');
        } else {
          rejected = saved;
          _log(
            id,
            'The file in Downloads did not pass its check: ${saved.path}',
          );
        }
      }
    }
    if (!downloaded && isManual(id)) {
      _log(
        id,
        'Looked for $name in ${downloadFolder(id)}'
        '${browserFolder == null ? '' : ' and $browserFolder'}.',
      );
      _set(
        id,
        ToolStatus(
          ToolPhase.failed,
          detail: rejected != null
              ? 'The file you downloaded (${rejected.path}) did not pass its '
                    'check: it is not complete or not the right file. Download '
                    'it again, then click Retry.'
              : 'The file is not there yet. Download $name (see "Download it '
                    'yourself" below), then click Retry.',
        ),
      );
      return null;
    }
    if (!downloaded) {
      Object? last;
      for (final url in [source.url, ...source.mirrors]) {
        if (cancel.cancelled) return null;
        _log(id, 'Downloading $url');
        _set(
          id,
          ToolStatus(
            ToolPhase.downloading,
            detail: 'Downloadingâ€¦',
            received: 0,
            total: source.size,
          ),
        );
        try {
          await downloader.fetch(
            Uri.parse(url),
            file,
            cancel: cancel,
            progress: (received, total) {
              final speed = meter.add(received);
              _status[id] = ToolStatus(
                ToolPhase.downloading,
                detail: 'Downloadingâ€¦',
                received: received,
                total: total ?? source.size,
                bytesPerSecond: speed ?? _status[id]?.bytesPerSecond,
              );
              notifyListeners();
            },
          );
          downloaded = true;
          break;
        } on DownloadCancelled {
          return null;
        } on Object catch (error) {
          last = error;
          _log(id, 'error: $error');
        }
      }
      if (!downloaded) {
        fail(id, 'download', '${last ?? 'The download failed.'}');
        return null;
      }
    }
    if (cancel.cancelled) return null;
    _set(
      id,
      const ToolStatus(ToolPhase.verifying, detail: 'Checking the fileâ€¦'),
    );
    if (!await _verified(id, file, source)) {
      final own = p.isWithin(workDirectory, file.path);
      _deleteDownload(file);
      fail(
        id,
        'check',
        own
            ? 'The downloaded file did not pass its check (SHA-256 or '
                  'publisher signature), so it was deleted and not run.'
            : 'The file you downloaded (${file.path}) did not pass its check '
                  '(SHA-256 or publisher signature), so it was not run.',
      );
      return null;
    }
    _set(
      id,
      const ToolStatus(
        ToolPhase.waiting,
        detail: 'Downloaded. Waiting to installâ€¦',
      ),
    );
    return file;
  }

  /// [file] matches the lock's SHA-256, or is signed by its publisher.
  Future<bool> _verified(
    SetupToolId id,
    File file,
    ToolDownload source, {
    bool quiet = false,
  }) async {
    if (source.size != null && file.lengthSync() != source.size) {
      if (!quiet) {
        _log(id, 'Size ${file.lengthSync()} bytes, expected ${source.size}.');
      }
      // Vendors may republish a signed file with another size: the signature
      // decides for signed files.
      if (source.sha256 != null) return false;
    }
    if (source.sha256 != null) {
      final hash = await EngineInstaller.hashOf(file);
      final ok = hash == source.sha256;
      if (!quiet) {
        _log(
          id,
          'SHA-256 $hash${ok ? ' (matches)' : ', expected ${source.sha256}'}',
        );
      }
      if (!ok) return false;
    }
    if (source.signer != null) {
      final check = await runner!.signature(file);
      final ok = check.matches(source.signer!);
      if (!quiet) {
        _log(
          id,
          'Signature ${check.status}, signed by "${check.subject}"'
          '${ok ? '' : ' (expected ${source.signer})'}',
        );
      }
      if (!ok) return false;
    }
    return source.verifiable;
  }

  Future<void> _installPymobiledevice3(
    CancelToken cancel,
    void Function(SetupToolId, String, String) fail,
    void Function(SetupToolId, bool, {String? detail, String? version}) done,
  ) async {
    const id = SetupToolId.pymobiledevice3;
    if (cancel.cancelled) {
      done(id, false);
      return;
    }
    _set(
      id,
      const ToolStatus(ToolPhase.installing, detail: 'Installing with pipâ€¦'),
    );
    final python = await probe?.find(SetupToolId.python);
    final exe = python?.path;
    if (exe == null) {
      fail(
        id,
        'python',
        'Python was not found after installing it. Restart $productName '
            'and click Install again.',
      );
      done(id, false);
      return;
    }
    final version = pinOf(id)!.version!;
    _log(id, '$exe -m pip install --user pymobiledevice3==$version');
    final (code, out) = await _command(exe, [
      '-m',
      'pip',
      'install',
      '--user',
      '--disable-pip-version-check',
      '--no-warn-script-location',
      '--prefer-binary',
      'pymobiledevice3==$version',
    ]);
    for (final line in out.split(RegExp(r'\r?\n'))) {
      if (line.trim().isNotEmpty) _log(id, line);
    }
    if (code != 0) {
      fail(
        id,
        'pip',
        'pip could not install pymobiledevice3 (exit code $code).',
      );
      done(id, false);
      return;
    }
    // pip --user puts its commands in a per-version Scripts folder.
    final (scriptsCode, scriptsOut) = await _command(exe, [
      '-c',
      "import sysconfig; print(sysconfig.get_path('scripts', 'nt_user'))",
    ]);
    final scripts = scriptsOut.trim().split(RegExp(r'\r?\n')).first.trim();
    if (scriptsCode == 0 && scripts.isNotEmpty) await _addPath([scripts]);
    done(id, true, version: version);
  }

  Future<bool> _installFlutter(
    void Function(SetupToolId, String, String) fail,
  ) async {
    const id = SetupToolId.flutter;
    final version = pinOf(id)!.version!;
    for (final (title, command) in [
      ('Install Flutter $version', XcrossCommands.flutterSdkInstall(version)),
      ('Use Flutter $version', XcrossCommands.flutterSdkUse(version)),
    ]) {
      _set(id, ToolStatus(ToolPhase.installing, detail: '$titleâ€¦'));
      final job = jobs.run(title, command, structured: true);
      void progress() {
        final p = job.progress;
        if (p == null) return;
        _status[id] = ToolStatus(
          ToolPhase.installing,
          detail: p.label.isEmpty ? '$titleâ€¦' : p.label,
          received: p.fraction == null ? null : (p.fraction! * 1000).round(),
          total: p.fraction == null ? null : 1000,
        );
        notifyListeners();
      }

      job.addListener(progress);
      final status = await job.done;
      job.removeListener(progress);
      for (final line in job.lines) {
        _log(id, line.text);
      }
      if (status != JobStatus.succeeded) {
        final error = job.issues
            .where((l) => l.text.startsWith('error'))
            .firstOrNull;
        fail(id, title, error?.text ?? '$title did not work.');
        return false;
      }
    }
    return true;
  }

  Future<bool> _installHostSet(
    void Function(SetupToolId, String, String) fail,
  ) async {
    const id = SetupToolId.hostSet;
    _set(id, const ToolStatus(ToolPhase.installing, detail: 'Installingâ€¦'));
    final job = jobs.run('Install host tools', XcrossCommands.setup(yes: true));
    final status = await job.done;
    for (final line in job.lines) {
      _log(id, line.text);
    }
    if (status != JobStatus.succeeded) {
      fail(
        id,
        'setup',
        'xcross setup did not work. Open the details to see why.',
      );
      return false;
    }
    return true;
  }
}

/// Runs at most [size] actions at once.
class _Slots {
  _Slots(this.size);

  final int size;
  int _running = 0;
  final List<Completer<void>> _waiting = [];

  Future<T> run<T>(Future<T> Function() action) async {
    if (_running >= size) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _running++;
    try {
      return await action();
    } finally {
      _running--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }
}
