import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../engine/engine_installer.dart';
import 'downloader.dart';
import 'setup_tools.dart';
// offers, downloaded with progress, checked against its SHA-256, and
// installed by the per-user installer (no administrator prompt). Studio
// closes so the installer can replace it; the installer opens it again.
// Linux has no installer (a portable .tar.gz): Studio asks for the Linux
// release and "Download" opens the website's download page instead.

/// The Studio installer the website offers now.
class StudioRelease {
  const StudioRelease({
    required this.version,
    required this.fileName,
    this.sizeBytes,
    this.sha256,
    this.url,
  });

  final String version;
  final String fileName;
  final int? sizeBytes;
  final String? sha256;

  /// A short-lived download link (only from [ReleaseApi.downloadLink]).
  final Uri? url;

  static StudioRelease? fromJson(Object? json) {
    if (json is! Map || json['ok'] != true) return null;
    final version = json['version'];
    final name = json['fileName'];
    if (version is! String || version.isEmpty || name is! String) return null;
    final sha = json['sha256'];
    final url = json['url'];
    return StudioRelease(
      version: version,
      fileName: p.basename(name),
      sizeBytes: json['sizeBytes'] is int ? json['sizeBytes'] as int : null,
      sha256: sha is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)
          ? sha.toLowerCase()
          : null,
      url: url is String && url.startsWith('https://') ? Uri.parse(url) : null,
    );
  }
}

/// Asks the release service. Faked in tests.
abstract class ReleaseApi {
  /// The current release, or null when none or unreachable.
  Future<StudioRelease?> current();

  /// The current release with a download link.
  Future<StudioRelease?> downloadLink();
}

/// [ReleaseApi] over the Supabase `public-release` function (the same one
/// the website's Download page calls).
class SupabaseReleaseApi implements ReleaseApi {
  SupabaseReleaseApi({
    required this.baseUrl,
    required this.publishableKey,
    this.platform = 'windows',
  });

  final Uri baseUrl;
  final String publishableKey;

  /// `windows` or `linux`: each platform has its own current release.
  final String platform;

  @visibleForTesting
  Uri get endpoint {
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    return baseUrl.replace(
      path: '$base/functions/v1/public-release',
      queryParameters: {'platform': platform},
    );
  }

  Future<StudioRelease?> _call(String method) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.openUrl(method, endpoint);
      request.headers.set('apikey', publishableKey);
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) return null;
      return StudioRelease.fromJson(jsonDecode(body));
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<StudioRelease?> current() => _call('GET');

  @override
  Future<StudioRelease?> downloadLink() => _call('POST');
}

/// Whether [offered] (the website's release) is a version to update this
/// build ([current]) to: a newer one. `v2.0.1`, `2.0.1+7` and ` 2.0.1 ` are
/// all 2.0.1; dotted numbers compare part by part (1.10.0 is above 1.9.0); an
/// older release than the build (a rollback on the website, or a build made
/// before its release was uploaded) is not offered as an "update". When
/// either side is no dotted number, any difference counts, as before.
@visibleForTesting
bool isNewerVersion(String offered, String current) {
  List<int>? parts(String text) {
    final match = RegExp(r'^[vV]?(\d+(?:\.\d+)*)').firstMatch(text.trim());
    if (match == null) return null;
    return [for (final part in match.group(1)!.split('.')) int.parse(part)];
  }

  final a = parts(offered);
  final b = parts(current);
  if (a == null || b == null) return offered.trim() != current.trim();
  for (var i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

class StudioUpdater extends ChangeNotifier {
  StudioUpdater({
    required this.api,
    required this.currentVersion,
    required this.workDirectory,
    required this.startInstaller,
    required this.quit,
    this.openDownloadPage,
    Downloader? downloader,
  }) : downloader = downloader ?? IoDownloader();

  final ReleaseApi api;

  /// This build's version (`--dart-define=APP_VERSION`, the same value the
  /// owner gives the release when uploading it).
  final String currentVersion;
  final String workDirectory;
  final Downloader downloader;

  /// Starts the installer outside the app's process group, so it keeps
  /// running when Studio closes. Returns whether it started.
  final Future<bool> Function(String executable, List<String> arguments)
  startInstaller;

  /// Closes Studio (after the installer started).
  final Future<void> Function() quit;

  /// Set where there is no installer to run (Linux): [install] opens the
  /// website's download page in the browser instead.
  final Future<void> Function()? openDownloadPage;

  /// Whether [install] downloads and installs the update by itself.
  bool get installsItself => openDownloadPage == null;

  /// A release other than this build, when the last check found one.
  StudioRelease? available;
  bool checking = false;
  bool busy = false;
  ToolStatus? progress;
  String? error;
  DateTime? _lastCheck;
  CancelToken? _cancel;

  static const checkEvery = Duration(hours: 6);

  Future<void> check({bool ifStale = false}) async {
    if (checking || busy || currentVersion.isEmpty) return;
    final last = _lastCheck;
    if (ifStale &&
        last != null &&
        DateTime.now().difference(last) < checkEvery) {
      return;
    }
    checking = true;
    notifyListeners();
    final release = await api.current();
    _lastCheck = DateTime.now();
    checking = false;
    // Offline: keep what the last check found.
    if (release != null) {
      available = isNewerVersion(release.version, currentVersion)
          ? release
          : null;
    }
    notifyListeners();
  }

  void cancel() => _cancel?.cancel();

  /// Downloads and starts the new installer, then closes Studio. Without an
  /// installer ([installsItself] false) it opens the download page.
  Future<bool> install() async {
    if (busy || available == null) return false;
    final openPage = openDownloadPage;
    if (openPage != null) {
      error = null;
      try {
        await openPage();
        return true;
      } on Object catch (e) {
        error = 'The download page could not be opened: $e';
        return false;
      } finally {
        notifyListeners();
      }
    }
    busy = true;
    error = null;
    progress = const ToolStatus(
      ToolPhase.downloading,
      detail: 'Getting the download linkâ€¦',
    );
    notifyListeners();
    final cancel = _cancel = CancelToken();
    try {
      final release = await api.downloadLink();
      final url = release?.url;
      if (release == null || url == null) {
        throw DownloadError(
          'The update is not available right now. Try again later.',
        );
      }
      if (release.sha256 == null) {
        throw DownloadError(
          'This update has no SHA-256 to check it with, so it was not '
          'downloaded. Download it from the website instead.',
        );
      }
      final file = File(p.join(workDirectory, 'studio', release.fileName));
      final meter = SpeedMeter();
      await downloader.fetch(
        url,
        file,
        cancel: cancel,
        progress: (received, total) {
          progress = ToolStatus(
            ToolPhase.downloading,
            detail: 'Downloading ${release.version}â€¦',
            received: received,
            total: total ?? release.sizeBytes,
            bytesPerSecond: meter.add(received) ?? progress?.bytesPerSecond,
          );
          notifyListeners();
        },
      );
      progress = const ToolStatus(
        ToolPhase.verifying,
        detail: 'Checking SHA-256â€¦',
      );
      notifyListeners();
      final hash = await EngineInstaller.hashOf(file);
      if (hash != release.sha256) {
        try {
          file.deleteSync();
        } on FileSystemException {
          // Deleted next time.
        }
        throw DownloadError(
          'The downloaded update does not match its SHA-256, so it was '
          'deleted and not run.',
        );
      }
      progress = const ToolStatus(
        ToolPhase.installing,
        detail: 'Starting the installerâ€¦',
      );
      notifyListeners();
      // The installer (Inno Setup, per user) shows its progress, closes this
      // window's files, and opens Studio again when it is done.
      final started = await startInstaller(file.path, const [
        '/SILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
      ]);
      if (!started) {
        throw DownloadError('The installer could not be started: ${file.path}');
      }
      await quit();
      return true;
    } on DownloadCancelled {
      error = null;
      return false;
    } on Object catch (e) {
      error = '$e';
      return false;
    } finally {
      busy = false;
      progress = null;
      _cancel = null;
      notifyListeners();
    }
  }
}
