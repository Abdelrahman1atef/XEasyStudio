import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cli/process_launcher.dart';
import '../product.dart';
import 'sha256.dart';
// (the engine stays AGPL and public; the paid app contains none of its code).
// The release has one archive per OS and CPU plus `SHA256SUMS.txt`
// (.github/workflows/release.yml in the public repository).

/// Where the engine's public releases live and what the assets are called.
class EngineReleases {
  const EngineReleases({this.baseUrl = defaultBaseUrl});

  /// The latest release of the public repository.
  static const defaultBaseUrl =
      'https://github.com/Abdelrahman1atef/xcross-studio/releases/latest/download';

  final String baseUrl;

  /// `--dart-define=ENGINE_RELEASE_URL=<base>` points the checklist at another
  /// place that serves the same asset names and `SHA256SUMS.txt` (a mirror, or
  /// a local test server); the default is the public repository's latest release.
  static EngineReleases fromEnvironment() {
    const url = String.fromEnvironment('ENGINE_RELEASE_URL');
    return url.trim().isEmpty
        ? const EngineReleases()
        : EngineReleases(baseUrl: url.trim().replaceAll(RegExp(r'/+$'), ''));
  }

  static const checksumsName = 'SHA256SUMS.txt';

  static const _latestDownload = '/releases/latest/download';

  Uri uriOf(String name) => Uri.parse('$baseUrl/$name');

  /// GitHub's `â€¦/releases/latest` page, which redirects to the newest
  /// release's tag. Null for a base that is not a GitHub "latest" download (a
  /// mirror or a test server): those are compared by checksum only.
  Uri? get latestPage => baseUrl.endsWith(_latestDownload)
      ? Uri.parse(baseUrl.substring(0, baseUrl.length - '/download'.length))
      : null;

  /// The same files from the release tagged [tag], so the checksums and the
  /// archive always come from one release.
  EngineReleases atTag(String tag) => baseUrl.endsWith(_latestDownload)
      ? EngineReleases(
          baseUrl:
              '${baseUrl.substring(0, baseUrl.length - _latestDownload.length)}'
              '/releases/download/${Uri.encodeComponent(tag)}',
        )
      : this;

  /// The tag in a `â€¦/releases/tag/<tag>` address, or null.
  static String? tagIn(Uri location) {
    final segments = location.pathSegments;
    final at = segments.lastIndexOf('tag');
    if (at < 1 || segments[at - 1] != 'releases' || at + 1 >= segments.length) {
      return null;
    }
    final tag = segments[at + 1].trim();
    return tag.isEmpty ? null : tag;
  }

  /// `xcross-windows-x64.zip`, `xcross-linux-arm64.tar.gz`, â€¦
  static String assetFor({required bool windows, required bool arm64}) =>
      'xcross-${windows ? 'windows' : 'linux'}-${arm64 ? 'arm64' : 'x64'}'
      '${windows ? '.zip' : '.tar.gz'}';

  static String assetForThisMachine() {
    final abi = Abi.current();
    return assetFor(
      windows: Platform.isWindows,
      arm64: abi == Abi.windowsArm64 || abi == Abi.linuxArm64,
    );
  }
}

/// An engine release version: `v2.0.9-xs.6` is 2.0.9, fork release 6. A
/// version without `-xs.N` (upstream) counts as fork release 0.
class EngineVersion implements Comparable<EngineVersion> {
  const EngineVersion(this.parts);

  /// `[major, minor, patch, xs]`.
  final List<int> parts;

  /// Null when [text] is not such a version (`unreleased`, a branch name, â€¦).
  static EngineVersion? tryParse(String text) {
    final match = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-xs\.(\d+))?$')
        .firstMatch(text.trim());
    if (match == null) return null;
    return EngineVersion([
      for (var i = 1; i <= 4; i++) int.parse(match.group(i) ?? '0'),
    ]);
  }

  @override
  int compareTo(EngineVersion other) {
    for (var i = 0; i < parts.length; i++) {
      final order = parts[i].compareTo(other.parts[i]);
      if (order != 0) return order;
    }
    return 0;
  }

  bool operator >(EngineVersion other) => compareTo(other) > 0;
}

/// Fetches release files over HTTPS. Faked in tests.
abstract class ReleaseFetcher {
  Future<String> getText(Uri uri);

  /// Streams [uri] into [destination]; [progress] gets bytes so far and the
  /// total when the server says it.
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  });

  /// Where [uri] redirects to, without following it; null when it does not
  /// redirect.
  Future<Uri?> redirectOf(Uri uri);
}

/// [ReleaseFetcher] over `dart:io` (follows GitHub's redirects, HTTPS only).
class IoReleaseFetcher implements ReleaseFetcher {
  IoReleaseFetcher({this.timeout = const Duration(minutes: 5)});

  final Duration timeout;

  Future<HttpClientResponse> _open(HttpClient client, Uri uri) async {
    if (uri.scheme != 'https') {
      throw EngineInstallError('Only https downloads are allowed: $uri');
    }
    final request = await client.getUrl(uri);
    request.headers.set('user-agent', productName);
    final response = await request.close().timeout(timeout);
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw EngineInstallError(
        'The download failed: HTTP ${response.statusCode} for $uri',
      );
    }
    return response;
  }

  @override
  Future<String> getText(Uri uri) async {
    final client = HttpClient();
    try {
      final response = await _open(client, uri);
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  }) async {
    final client = HttpClient();
    try {
      final response = await _open(client, uri);
      final total = response.contentLength >= 0 ? response.contentLength : null;
      var received = 0;
      final sink = destination.openWrite();
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          progress?.call(received, total);
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<Uri?> redirectOf(Uri uri) async {
    if (uri.scheme != 'https') {
      throw EngineInstallError('Only https downloads are allowed: $uri');
    }
    final client = HttpClient();
    try {
      final request = await client.headUrl(uri);
      request.followRedirects = false;
      request.headers.set('user-agent', productName);
      final response = await request.close().timeout(timeout);
      await response.drain<void>();
      if (!response.isRedirect) return null;
      final location = response.headers.value(HttpHeaders.locationHeader);
      return location == null ? null : uri.resolve(location);
    } finally {
      client.close(force: true);
    }
  }
}

/// Why an install did not finish, in words for the user.
class EngineInstallError implements Exception {
  EngineInstallError(this.message);
  final String message;

  @override
  String toString() => message;
}

enum EngineInstallStep { checksums, download, verify, extract, replace, done }

/// Whether the public release has a newer engine than the one installed.
enum EngineUpdateStatus {
  /// The installed engine is the latest release.
  upToDate,

  /// The latest release is a different (newer) engine.
  available,

  /// Not known: no engine installed by the app, one installed from a local
  /// archive, or the release could not be read (offline, GitHub down).
  unknown,
}

/// What an install left behind.
class EngineInstallResult {
  const EngineInstallResult({
    required this.executable,
    required this.asset,
    required this.sha256,
  });

  final String executable;
  final String asset;
  final String sha256;
}

/// Installs, updates and removes the engine under `<config>/xcross/`.
class EngineInstaller {
  EngineInstaller({
    required this.fetcher,
    required this.launcher,
    required this.configDirectory,
    this.releases = const EngineReleases(),
    this.retryDelay = const Duration(milliseconds: 700),
    String? asset,
    bool? windows,
  }) : _asset = asset ?? EngineReleases.assetForThisMachine(),
       _windows = windows ?? Platform.isWindows;

  final ReleaseFetcher fetcher;
  final ProcessLauncher launcher;
  final String configDirectory;
  final EngineReleases releases;

  /// Wait between tries at renaming the engine folder (tests use zero).
  final Duration retryDelay;
  final String _asset;
  final bool _windows;

  /// The managed install folder. Only this folder is ever replaced or deleted.
  String get managedDirectory => p.join(configDirectory, 'xcross');

  String get _marker => p.join(managedDirectory, '.release.json');

  /// The managed engine's executable, or null when it is not installed.
  String? get executable {
    final file = File(
      p.join(managedDirectory, 'bin', _windows ? 'xcross.exe' : 'xcross'),
    );
    return file.existsSync() ? file.path : null;
  }

  /// `{asset, sha256, installedAt, version}` of the managed install, if any.
  /// `version` (the release tag) is missing from installs made before it was
  /// recorded, and when the release's tag could not be read.
  Map<String, Object?>? get installed {
    try {
      final json = jsonDecode(File(_marker).readAsStringSync());
      return json is Map<String, Object?> ? json : null;
    } on Object {
      return null;
    }
  }

  /// The newest release's tag (`v2.0.9-xs.6`), from where GitHub's "latest"
  /// page redirects. Null for a mirror, offline, or an unexpected answer.
  Future<String?> latestTag() async {
    final page = releases.latestPage;
    if (page == null) return null;
    try {
      final location = await fetcher.redirectOf(page);
      return location == null ? null : EngineReleases.tagIn(location);
    } on Object {
      return null;
    }
  }

  /// Compares the installed engine with the latest public release, by version
  /// when both are known: only a higher version is an update, so a rebuilt
  /// archive or a withdrawn newest release never asks for one. Otherwise (an
  /// install from before versions were recorded, a mirror) a different
  /// SHA-256 for this machine's archive means a newer engine. Never throws.
  Future<EngineUpdateStatus> checkForUpdate() async {
    final record = installed;
    final current = record?['sha256'];
    if (current is! String || record?['source'] == 'local') {
      return EngineUpdateStatus.unknown;
    }
    final recorded = record?['version'];
    final mine = recorded is String ? EngineVersion.tryParse(recorded) : null;
    if (mine != null) {
      final tag = await latestTag();
      final latest = tag == null ? null : EngineVersion.tryParse(tag);
      if (latest != null) {
        return latest > mine
            ? EngineUpdateStatus.available
            : EngineUpdateStatus.upToDate;
      }
    }
    try {
      final sums = await fetcher.getText(
        releases.uriOf(EngineReleases.checksumsName),
      );
      final latest = checksumFor(sums, _asset);
      if (latest == null) return EngineUpdateStatus.unknown;
      return latest == current.toLowerCase()
          ? EngineUpdateStatus.upToDate
          : EngineUpdateStatus.available;
    } on Object {
      return EngineUpdateStatus.unknown;
    }
  }

  /// The hash `SHA256SUMS.txt` lists for [asset] (`<hash>  <name>` lines, the
  /// name optionally starting with `*`), or null.
  static String? checksumFor(String sums, String asset) {
    for (final line in const LineSplitter().convert(sums)) {
      final match = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$')
          .firstMatch(line.trim());
      if (match != null && p.basename(match.group(2)!) == asset) {
        return match.group(1)!.toLowerCase();
      }
    }
    return null;
  }

  /// The SHA-256 of [file], streamed.
  static Future<String> hashOf(File file) async {
    final sha = Sha256();
    await for (final chunk in file.openRead()) {
      sha.add(chunk);
    }
    return sha.close();
  }

  /// Downloads the latest release, checks its SHA-256, and swaps it in. A
  /// failure at any step leaves the current install untouched.
  ///
  /// [localArchive] is a developer override: install from a zip or tar.gz built
  /// on this machine instead of the public release. It is not checked against
  /// `SHA256SUMS.txt` (there is none), but its hash is recorded.
  Future<EngineInstallResult> install({
    File? localArchive,
    void Function(EngineInstallStep step, double? fraction)? progress,
  }) async {
    final work = Directory(p.join(configDirectory, 'xcross.install'));
    if (work.existsSync()) work.deleteSync(recursive: true);
    work.createSync(recursive: true);
    try {
      final File archive;
      final String actual;
      String? version;
      if (localArchive != null) {
        if (!localArchive.existsSync()) {
          throw EngineInstallError(
            'The archive was not found: ${localArchive.path}',
          );
        }
        archive = localArchive;
        actual = await hashOf(archive);
      } else {
        progress?.call(EngineInstallStep.checksums, null);
        // One release by its tag, when known: a release published during the
        // download cannot mix its checksums with the older archive.
        version = await latestTag();
        final from = version == null ? releases : releases.atTag(version);
        final String sums;
        try {
          sums = await fetcher.getText(
            from.uriOf(EngineReleases.checksumsName),
          );
        } on EngineInstallError {
          rethrow;
        } on Object catch (error) {
          throw EngineInstallError(
            'Could not read the release checksums: $error',
          );
        }
        final expected = checksumFor(sums, _asset);
        if (expected == null) {
          throw EngineInstallError(
            '${EngineReleases.checksumsName} does not list $_asset, so it '
            'cannot be checked. Nothing was installed.',
          );
        }

        archive = File(p.join(work.path, _asset));
        progress?.call(EngineInstallStep.download, 0);
        try {
          await fetcher.download(
            from.uriOf(_asset),
            archive,
            progress: (received, total) => progress?.call(
              EngineInstallStep.download,
              total == null || total == 0 ? null : received / total,
            ),
          );
        } on EngineInstallError {
          rethrow;
        } on Object catch (error) {
          throw EngineInstallError('The download failed: $error');
        }

        progress?.call(EngineInstallStep.verify, null);
        actual = await hashOf(archive);
        if (actual != expected) {
          throw EngineInstallError(
            'The downloaded file does not match its SHA-256 '
            '(expected $expected, got $actual). It was deleted and nothing '
            'was installed.',
          );
        }
      }

      progress?.call(EngineInstallStep.extract, null);
      final staging = Directory(p.join(work.path, 'extracted'))..createSync();
      await _extract(archive, staging);
      final exe = File(
        p.join(staging.path, 'bin', _windows ? 'xcross.exe' : 'xcross'),
      );
      if (!exe.existsSync()) {
        throw EngineInstallError(
          'The archive does not contain bin/${p.basename(exe.path)}. '
          'Nothing was installed.',
        );
      }

      progress?.call(EngineInstallStep.replace, null);
      File(p.join(staging.path, '.release.json')).writeAsStringSync(
        jsonEncode({
          'asset': _asset,
          'sha256': actual,
          'installedAt': DateTime.now().toUtc().toIso8601String(),
          'version': ?version,
          // A developer's own archive is never compared with the release.
          if (localArchive != null) 'source': 'local',
        }),
      );
      final target = Directory(managedDirectory);
      await swapIn(staging, target);
      progress?.call(EngineInstallStep.done, 1);
      return EngineInstallResult(
        executable: executable!,
        asset: _asset,
        sha256: actual,
      );
    } finally {
      if (work.existsSync()) {
        try {
          work.deleteSync(recursive: true);
        } on FileSystemException {
          // A scanner may hold the file; the next install clears it.
        }
      }
    }
  }

  /// Puts the extracted engine in [target] and keeps the old one aside until
  /// the swap worked. Windows refuses to rename a folder while any program has
  /// a file inside it open (a second Studio window's device watch, a screen
  /// helper, a build, a virus scanner: "Access is denied", errno 5). So: a few
  /// tries at renaming the whole folder, then file by file (a running .exe can
  /// be renamed although it cannot be overwritten or deleted). A failure puts
  /// the old engine back.
  Future<void> swapIn(Directory staging, Directory target) async {
    _clearStaleOld();
    if (!target.existsSync()) {
      staging.renameSync(target.path);
      return;
    }
    final old = _freshOld();
    var moved = false;
    for (var attempt = 0; attempt < 4 && !moved; attempt++) {
      try {
        target.renameSync(old.path);
        moved = true;
      } on FileSystemException {
        if (attempt < 3) await Future<void>.delayed(retryDelay);
      }
    }
    if (moved) {
      try {
        staging.renameSync(target.path);
      } on Object {
        old.renameSync(target.path); // put it back
        rethrow;
      }
    } else {
      _swapFiles(staging, target, old);
    }
    _dropQuietly(old);
  }

  /// Moves the files of [target] into [old], then those of [staging] into
  /// [target]. Folders stay where they are, so a folder with an open file in
  /// it is no problem. On a file that cannot be moved, everything moved so far
  /// goes back and the user is told which file is in use.
  void _swapFiles(Directory staging, Directory target, Directory old) {
    final done = <(String, String)>[];
    void move(String from, String to) {
      Directory(p.dirname(to)).createSync(recursive: true);
      File(from).renameSync(to);
      done.add((from, to));
    }

    List<File> filesIn(Directory dir) => dir
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();

    try {
      old.createSync(recursive: true);
      for (final file in filesIn(target)) {
        move(
          file.path,
          p.join(old.path, p.relative(file.path, from: target.path)),
        );
      }
      for (final file in filesIn(staging)) {
        move(
          file.path,
          p.join(target.path, p.relative(file.path, from: staging.path)),
        );
      }
    } on FileSystemException catch (error) {
      for (final (from, to) in done.reversed) {
        try {
          File(to).renameSync(from);
        } on FileSystemException {
          // Left where it is; the next install tries again.
        }
      }
      _dropQuietly(old);
      final name = p.basename(error.path ?? '');
      throw EngineInstallError(
        'Windows cannot replace the engine while ${name.isEmpty ? 'a file' : name} '
        'is in use. Close other XEasy Studio windows and any running xcross, '
        'then try again. Nothing was changed.',
      );
    }
    // Folders only the old engine had are empty now.
    final folders =
        target
            .listSync(recursive: true, followLinks: false)
            .whereType<Directory>()
            .toList()
          ..sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final folder in folders) {
      try {
        folder.deleteSync();
      } on FileSystemException {
        // Not empty: it holds part of the new engine.
      }
    }
  }

  /// `xcross.old`, emptied; or a fresh name when a program still holds a file
  /// of an earlier one (a renamed .exe that was running at the time).
  Directory _freshOld() {
    final old = Directory('$managedDirectory.old');
    if (old.existsSync()) {
      try {
        old.deleteSync(recursive: true);
      } on FileSystemException {
        return Directory(
          '$managedDirectory.old-${DateTime.now().millisecondsSinceEpoch}',
        );
      }
    }
    return old;
  }

  void _clearStaleOld() {
    final base = p.basename(managedDirectory);
    try {
      for (final entry in Directory(
        configDirectory,
      ).listSync(followLinks: false)) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('$base.old-')) {
          _dropQuietly(entry);
        }
      }
    } on FileSystemException {
      // Housekeeping only.
    }
  }

  void _dropQuietly(Directory directory) {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // Still in use; the next install clears it.
    }
  }

  /// Deletes the managed folder (and nothing else).
  void remove() {
    final target = Directory(managedDirectory);
    if (target.existsSync()) target.deleteSync(recursive: true);
  }

  /// Windows' own tar (System32), not whatever `tar` comes first on PATH
  /// (Git's GNU tar cannot read zip), and never a PATH lookup that can fail.
  static String tarFor({
    required bool windows,
    Map<String, String>? environment,
  }) {
    if (!windows) return 'tar';
    final root = (environment ?? Platform.environment)['SystemRoot'];
    if (root == null || root.isEmpty) return 'tar';
    final tar = p.windows.join(root, 'System32', 'tar.exe');
    return File(tar).existsSync() ? tar : 'tar';
  }

  /// `tar` reads zip and tar.gz on Windows 10+ (bsdtar) and tar.gz on Linux.
  Future<void> _extract(File archive, Directory into) async {
    final process = await launcher.start(tarFor(windows: _windows), [
      '-xf',
      archive.path,
      '-C',
      into.path,
    ]);
    final stderr = StringBuffer();
    final sub = process.stderr.transform(utf8.decoder).listen(stderr.write);
    final stdoutDone = process.stdout.drain<void>();
    final code = await process.exitCode;
    await stdoutDone;
    await sub.cancel();
    if (code != 0) {
      throw EngineInstallError(
        'Could not unpack the download (tar exited with $code). '
                '${stderr.toString().trim()}'
            .trim(),
      );
    }
  }
}
