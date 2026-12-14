// Fakes for the spec 045 setup: no network, no installers, no PowerShell.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/engine/sha256.dart';
import 'package:xeasy_studio/src/setup/downloader.dart';
import 'package:xeasy_studio/src/setup/installer_runner.dart';
import 'package:xeasy_studio/src/setup/setup_tools.dart';
import 'package:xeasy_studio/src/setup/tool_probe.dart';
import 'package:xeasy_studio/src/toolchain/toolchain_lock.dart';

/// What every fake download contains.
final fakeInstallerBytes = utf8.encode('fake installer');

/// The real lock, with every SHA-256 set to [fakeInstallerBytes]' and no
/// sizes, so fake downloads pass the checks.
ToolchainLock testLock() {
  final json =
      jsonDecode(File(ToolchainLock.assetPath).readAsStringSync())
          as Map<String, Object?>;
  final hash = Sha256.hex(fakeInstallerBytes);
  final tools = json['tools']! as Map<String, Object?>;
  for (final tool in tools.values) {
    final windows = (tool! as Map<String, Object?>)['windows'];
    if (windows is! Map) continue;
    for (final download in windows.values) {
      (download as Map<String, Object?>)
        ..remove('size')
        ..['sha256'] = hash;
    }
  }
  return ToolchainLock.parse(jsonEncode(json));
}

/// Answers from a map the test changes as tools get installed.
class FakeProbe implements ToolProbe {
  FakeProbe(this.results);

  final Map<SetupToolId, ToolFinding> results;
  final List<SetupToolId> asked = [];

  @override
  Future<ToolFinding> find(SetupToolId id) async {
    asked.add(id);
    return results[id] ?? const ToolFinding.missing();
  }
}

class FakeDownloader implements Downloader {
  FakeDownloader({this.fail = const {}, this.hold});

  /// Hosts (or file names) whose download fails.
  final Set<String> fail;

  /// Downloads wait for this before finishing (to test Stop).
  final Future<void>? hold;
  final List<Uri> fetched = [];

  @override
  Future<void> fetch(
    Uri uri,
    File destination, {
    required CancelToken cancel,
    void Function(int received, int? total)? progress,
  }) async {
    fetched.add(uri);
    if (fail.contains(p.basename(uri.path)) || fail.contains(uri.host)) {
      throw DownloadError('The download failed: HTTP 404 from ${uri.host}.');
    }
    progress?.call(0, fakeInstallerBytes.length);
    if (hold != null) await hold;
    if (cancel.cancelled) throw const DownloadCancelled();
    destination.parent.createSync(recursive: true);
    destination.writeAsBytesSync(fakeInstallerBytes);
    progress?.call(fakeInstallerBytes.length, fakeInstallerBytes.length);
  }
}

/// Records what would run. A successful install marks the tool found in
/// [probe] (the file lives in `<work>/<tool id>/`).
class FakeInstallerRunner implements InstallerRunner {
  FakeInstallerRunner({
    this.probe,
    this.exitCodes = const {},
    this.declineElevation = false,
    this.signatureStatus = 'Valid',
    this.onInstall,
  });

  final FakeProbe? probe;

  /// Called with each installer's tool id and arguments as it "runs" (to
  /// write the log a real installer would).
  final void Function(String tool, List<String> arguments)? onInstall;

  /// Exit code by tool id (default 0).
  final Map<String, int> exitCodes;
  final bool declineElevation;
  final String signatureStatus;

  final List<File> runs = [];
  final List<List<String>> elevatedRuns = [];
  final List<String> addedToPath = [];
  final List<String> removedFromPath = [];

  /// The tool a file installs: its folder in Studio's download folder, or
  /// its name (`swift-….exe`) for one the user downloaded themselves.
  static String toolOf(File file) {
    final folder = p.basename(p.dirname(file.path));
    if (SetupToolId.values.any((id) => id.name == folder)) return folder;
    final name = p.basename(file.path).toLowerCase();
    return SetupToolId.values.firstWhere((id) => name.startsWith(id.name)).name;
  }

  void _installed(String tool) {
    final id = SetupToolId.values.byName(tool);
    // No version: a tool with no readable version counts as installed.
    probe?.results[id] = ToolFinding.found(path: 'C:\\tools\\$tool.exe');
  }

  @override
  Future<SignatureCheck> signature(File file) async => SignatureCheck(
    status: signatureStatus,
    subject:
        'CN=x, O=Microsoft Corporation, O=Apple Inc., '
        'O=Python Software Foundation',
  );

  @override
  Future<int> run(File file, List<String> arguments) async {
    runs.add(file);
    onInstall?.call(toolOf(file), arguments);
    final code = exitCodes[toolOf(file)] ?? 0;
    if (installerOkCodes.contains(code)) _installed(toolOf(file));
    return code;
  }

  @override
  Future<Map<String, int>> runElevated(
    List<ElevatedStep> steps,
    Directory work,
  ) async {
    if (declineElevation) throw const ElevationDeclined();
    elevatedRuns.add([for (final s in steps) s.id]);
    return {
      for (final s in steps)
        s.id: () {
          onInstall?.call(s.id, s.arguments);
          final code = exitCodes[s.id] ?? 0;
          if (installerOkCodes.contains(code)) _installed(s.id);
          return code;
        }(),
    };
  }

  @override
  Future<void> addToUserPath(List<String> directories) async =>
      addedToPath.addAll(directories);

  @override
  Future<void> removeFromUserPath(List<String> directories) async =>
      removedFromPath.addAll(directories);

  @override
  Future<int?> freeSpace(String path) async => 500000000000;
}
