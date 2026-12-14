import 'dart:async';
import 'dart:io';

import '../product.dart';
// installer keeps its own simpler fetcher; this one serves the large vendor
// installers (Swift is over 2 GB).

/// Thrown when the user stopped a download.
class DownloadCancelled implements Exception {
  const DownloadCancelled();

  @override
  String toString() => 'Stopped.';
}

/// Why a download did not finish, in words for the user.
class DownloadError implements Exception {
  DownloadError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Lets the user stop every download of one setup run.
class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  void onCancel(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);
}

/// Downloads one file. Faked in tests.
abstract class Downloader {
  /// Streams [uri] into [destination]. A `<destination>.part` file left by an
  /// earlier, stopped download is continued when the server allows it.
  /// [progress] gets the bytes so far (including the resumed part) and the
  /// total when known.
  Future<void> fetch(
    Uri uri,
    File destination, {
    required CancelToken cancel,
    void Function(int received, int? total)? progress,
  });
}

/// [Downloader] over `dart:io`: HTTPS only, follows redirects, resumes with
/// an HTTP Range request.
class IoDownloader implements Downloader {
  IoDownloader({this.idleTimeout = const Duration(seconds: 60)});

  /// A connection that sends nothing for this long is dropped.
  final Duration idleTimeout;

  @override
  Future<void> fetch(
    Uri uri,
    File destination, {
    required CancelToken cancel,
    void Function(int received, int? total)? progress,
  }) async {
    if (uri.scheme != 'https') {
      throw DownloadError('Only https downloads are allowed: $uri');
    }
    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await _fetchOnce(
          uri,
          destination,
          cancel: cancel,
          progress: progress,
        );
        return;
      } on DownloadCancelled {
        rethrow;
      } on Object catch (error) {
        if (cancel.cancelled) throw const DownloadCancelled();
        if (attempt == maxAttempts) {
          if (error is DownloadError) rethrow;
          if (error is TimeoutException) {
            throw DownloadError(
              'The download from ${uri.host} stalled. Check the internet '
              'connection and try again: it continues where it stopped.',
            );
          }
          throw DownloadError('The download from ${uri.host} failed: $error');
        }
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      }
    }
  }

  Future<void> _fetchOnce(
    Uri uri,
    File destination, {
    required CancelToken cancel,
    void Function(int received, int? total)? progress,
  }) async {
    if (cancel.cancelled) throw const DownloadCancelled();
    final part = File('${destination.path}.part');
    await part.parent.create(recursive: true);
    var have = part.existsSync() ? part.lengthSync() : 0;
    final client = HttpClient()..idleTimeout = idleTimeout;
    void stop() => client.close(force: true);
    cancel.onCancel(stop);
    IOSink? sink;
    try {
      final request = await client.getUrl(uri);
      request.headers.set('user-agent', productName);
      if (have > 0) request.headers.set('range', 'bytes=$have-');
      final response = await request.close().timeout(idleTimeout);
      final int? total;
      if (response.statusCode == 206 && have > 0) {
        final length = response.contentLength;
        total = length >= 0 ? have + length : null;
        sink = part.openWrite(mode: FileMode.append);
      } else if (response.statusCode == 200) {
        // No resume (or nothing to resume): start over.
        have = 0;
        total = response.contentLength >= 0 ? response.contentLength : null;
        sink = part.openWrite();
      } else if (response.statusCode == 416 && have > 0) {
        // The part file is already complete.
        await response.drain<void>();
        await part.rename(destination.path);
        return;
      } else {
        await response.drain<void>();
        throw DownloadError(
          'The download failed: HTTP ${response.statusCode} from ${uri.host}.',
        );
      }
      var received = have;
      progress?.call(received, total);
      await for (final chunk in response.timeout(idleTimeout)) {
        if (cancel.cancelled) throw const DownloadCancelled();
        sink.add(chunk);
        received += chunk.length;
        progress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (cancel.cancelled) throw const DownloadCancelled();
      if (total != null && received != total) {
        throw DownloadError(
          'The download from ${uri.host} ended early ($received of $total '
          'bytes). Try again: it continues where it stopped.',
        );
      }
      if (destination.existsSync()) destination.deleteSync();
      await part.rename(destination.path);
    } finally {
      cancel.removeListener(stop);
      try {
        await sink?.close();
      } on Object {
        // The connection was closed under it; the part file stays.
      }
      client.close(force: true);
    }
  }
}

/// Measures download speed over the last few seconds.
class SpeedMeter {
  SpeedMeter({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final List<(DateTime, int)> _samples = [];

  /// Records [received] bytes now; returns bytes per second, or null.
  double? add(int received) {
    final now = _clock();
    _samples.add((now, received));
    while (_samples.length > 2 &&
        now.difference(_samples.first.$1) > const Duration(seconds: 5)) {
      _samples.removeAt(0);
    }
    final (start, bytes) = _samples.first;
    final ms = now.difference(start).inMilliseconds;
    if (ms < 500) return null;
    return (received - bytes) * 1000 / ms;
  }
}
