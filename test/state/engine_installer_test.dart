import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/engine/engine_installer.dart';
import 'package:xeasy_studio/src/engine/sha256.dart';

import '../support/fake_launcher.dart';

const _asset = 'xcross-windows-x64.zip';

/// Serves a release from memory. `archive` is what the download writes.
class _Fetcher implements ReleaseFetcher {
  _Fetcher({required this.sums, required this.archive});
  String sums;
  List<int> archive;
  final requests = <String>[];
  bool failDownload = false;

  /// The newest release's tag, as GitHub's "latest" page redirects to it;
  /// null for no redirect (a release whose version is not known).
  String? latest;
  final redirectsAsked = <String>[];

  @override
  Future<String> getText(Uri uri) async {
    requests.add(uri.toString());
    return sums;
  }

  @override
  Future<Uri?> redirectOf(Uri uri) async {
    redirectsAsked.add(uri.toString());
    final tag = latest;
    return tag == null ? null : uri.resolve('tag/$tag');
  }

  @override
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  }) async {
    requests.add(uri.toString());
    if (failDownload) throw const SocketException('connection reset');
    destination.writeAsBytesSync(archive);
    progress?.call(archive.length, archive.length);
  }
}

/// A fake `tar -xf <archive> -C <dir>` that "extracts" a bin/xcross.exe.
FakeLauncher _tar({bool ok = true, bool withExe = true}) => FakeLauncher(
  onStart: (process, arguments) async {
    if (!ok) {
      process.err('tar: Unrecognized archive format');
      await process.exit(1);
      return;
    }
    final into = arguments[arguments.indexOf('-C') + 1];
    if (withExe) {
      File(p.join(into, 'bin', 'xcross.exe'))
        ..createSync(recursive: true)
        ..writeAsStringSync('engine');
    }
    await process.exit(0);
  },
);

Matcher _error(String part) => throwsA(
  isA<EngineInstallError>().having((e) => e.message, 'message', contains(part)),
);

void main() {
  late Directory config;
  final bytes = utf8.encode('pretend this is a zip');
  late String hash;
  setUp(() {
    config = Directory.systemTemp.createTempSync('studio-engine-');
    hash = Sha256.hex(bytes);
  });
  tearDown(() => config.deleteSync(recursive: true));

  EngineInstaller installer(ReleaseFetcher fetcher, FakeLauncher launcher) =>
      EngineInstaller(
        fetcher: fetcher,
        launcher: launcher,
        configDirectory: config.path,
        asset: _asset,
        windows: true,
      );

  group('SHA-256 (FIPS 180-4 vectors)', () {
    test('empty, abc, the two-block message and a million a', () {
      expect(
        Sha256.hex(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        Sha256.hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        Sha256.hex(
          utf8.encode(
            'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
          ),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      final sha = Sha256();
      final chunk = List.filled(1000, 0x61);
      for (var i = 0; i < 1000; i++) {
        sha.add(chunk);
      }
      expect(
        sha.close(),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });
  });

  group('release files', () {
    test('asset names follow the public release workflow', () {
      expect(
        EngineReleases.assetFor(windows: true, arm64: false),
        'xcross-windows-x64.zip',
      );
      expect(
        EngineReleases.assetFor(windows: true, arm64: true),
        'xcross-windows-arm64.zip',
      );
      expect(
        EngineReleases.assetFor(windows: false, arm64: false),
        'xcross-linux-x64.tar.gz',
      );
      expect(
        EngineReleases.assetFor(windows: false, arm64: true),
        'xcross-linux-arm64.tar.gz',
      );
    });

    test('SHA256SUMS.txt lines, with or without a star, any case', () {
      final sums =
          '${hash.toUpperCase()}  $_asset\n${'a' * 64} *other.zip\nnot a line\n';
      expect(EngineInstaller.checksumFor(sums, _asset), hash);
      expect(EngineInstaller.checksumFor(sums, 'other.zip'), 'a' * 64);
      expect(EngineInstaller.checksumFor(sums, 'missing.zip'), isNull);
    });

    test('the latest page, one tag\'s files and the tag in a redirect', () {
      const latest = EngineReleases();
      expect(
        latest.latestPage.toString(),
        'https://github.com/Abdelrahman1atef/xcross-studio/releases/latest',
      );
      expect(
        latest.atTag('v2.0.9-xs.6').uriOf(_asset).toString(),
        'https://github.com/Abdelrahman1atef/xcross-studio/releases/download/'
        'v2.0.9-xs.6/$_asset',
      );
      expect(
        EngineReleases.tagIn(
          Uri.parse('https://github.com/o/r/releases/tag/v2.0.9-xs.6'),
        ),
        'v2.0.9-xs.6',
      );
      expect(
        EngineReleases.tagIn(Uri.parse('https://github.com/o/r/releases')),
        isNull,
      );
      // A mirror serves only the files: no tag, no per-tag folder.
      const mirror = EngineReleases(baseUrl: 'https://mirror.example/xcross');
      expect(mirror.latestPage, isNull);
      expect(mirror.atTag('v1.0.0').baseUrl, mirror.baseUrl);
    });

    test('versions compare by number, and the fork release counts', () {
      EngineVersion v(String text) => EngineVersion.tryParse(text)!;
      expect(v('v2.0.9-xs.10') > v('v2.0.9-xs.9'), isTrue);
      expect(v('2.1.0') > v('v2.0.9-xs.9'), isTrue);
      expect(v('v2.0.9-xs.1') > v('2.0.9'), isTrue);
      expect(v('v2.0.9-xs.6').compareTo(v('2.0.9-xs.6')), 0);
      expect(EngineVersion.tryParse('unreleased'), isNull);
      expect(EngineVersion.tryParse('main'), isNull);
    });
  });

  group('install', () {
    test(
      'downloads, verifies, extracts and swaps in; no work files left',
      () async {
        final fetcher = _Fetcher(sums: '$hash  $_asset\n', archive: bytes);
        final steps = <EngineInstallStep>[];
        final result = await installer(fetcher, _tar()).install(
          progress: (step, _) {
            if (steps.isEmpty || steps.last != step) steps.add(step);
          },
        );
        expect(File(result.executable).existsSync(), isTrue);
        expect(result.sha256, hash);
        expect(steps, [
          EngineInstallStep.checksums,
          EngineInstallStep.download,
          EngineInstallStep.verify,
          EngineInstallStep.extract,
          EngineInstallStep.replace,
          EngineInstallStep.done,
        ]);
        expect(fetcher.requests.first, endsWith('/SHA256SUMS.txt'));
        expect(fetcher.requests.last, endsWith('/$_asset'));
        expect(
          Directory(p.join(config.path, 'xcross.install')).existsSync(),
          isFalse,
        );
        final marker = installer(fetcher, _tar()).installed!;
        expect(marker['sha256'], hash);
        expect(marker['asset'], _asset);
      },
    );

    test(
      'a hash mismatch installs nothing and keeps the current engine',
      () async {
        final good = _Fetcher(sums: '$hash  $_asset\n', archive: bytes);
        await installer(good, _tar()).install();
        final bad = _Fetcher(sums: '${'0' * 64}  $_asset\n', archive: bytes);
        await expectLater(
          installer(bad, _tar()).install(),
          _error('does not match its SHA-256'),
        );
        expect(
          File(p.join(config.path, 'xcross', 'bin', 'xcross.exe'))
              .readAsStringSync(),
          'engine',
        );
        expect(
          installer(bad, _tar()).installed!['sha256'],
          hash,
          reason: 'the old install is intact',
        );
      },
    );

    test(
      'an asset missing from the checksums is refused before any download',
      () async {
        final fetcher = _Fetcher(
          sums: '${'a' * 64}  other.zip\n',
          archive: bytes,
        );
        await expectLater(
          installer(fetcher, _tar()).install(),
          _error('does not list $_asset'),
        );
        expect(fetcher.requests, hasLength(1), reason: 'only the checksums');
      },
    );

    test(
      'a failed download, a bad archive and no bin/xcross each say why',
      () async {
        final fetcher = _Fetcher(sums: '$hash  $_asset\n', archive: bytes)
          ..failDownload = true;
        await expectLater(
          installer(fetcher, _tar()).install(),
          _error('The download failed'),
        );
        fetcher.failDownload = false;
        await expectLater(
          installer(fetcher, _tar(ok: false)).install(),
          _error('Could not unpack'),
        );
        await expectLater(
          installer(fetcher, _tar(withExe: false)).install(),
          _error('does not contain bin/xcross.exe'),
        );
        expect(
          Directory(p.join(config.path, 'xcross')).existsSync(),
          isFalse,
          reason: 'nothing half-installed',
        );
      },
    );

    test(
      'an update replaces the managed folder; remove deletes only that folder',
      () async {
        final first = _Fetcher(sums: '$hash  $_asset\n', archive: bytes);
        await installer(first, _tar()).install();
        File(p.join(config.path, 'settings.json')).writeAsStringSync('{}');
        final newer = utf8.encode('a newer zip');
        final second = _Fetcher(
          sums: '${Sha256.hex(newer)}  $_asset\n',
          archive: newer,
        );
        final engine = installer(second, _tar());
        await engine.install();
        expect(engine.installed!['sha256'], Sha256.hex(newer));
        expect(
          Directory(p.join(config.path, 'xcross.old')).existsSync(),
          isFalse,
        );
        engine.remove();
        expect(Directory(p.join(config.path, 'xcross')).existsSync(), isFalse);
        expect(
          File(p.join(config.path, 'settings.json')).existsSync(),
          isTrue,
          reason: 'nothing outside xcross/ is touched',
        );
        expect(engine.executable, isNull);
      },
    );

    // Windows refuses to rename a folder while a program uses it ("Access is
    // denied", errno 5): the update must still work, or say which file is open.
    group('engine folder in use (Windows)', () {
      EngineInstaller fast(ReleaseFetcher fetcher) => EngineInstaller(
        fetcher: fetcher,
        launcher: _tar(),
        configDirectory: config.path,
        asset: _asset,
        windows: true,
        retryDelay: Duration.zero,
      );

      Future<EngineInstaller> installedFirst() async {
        await fast(_Fetcher(sums: '$hash  $_asset\n', archive: bytes))
            .install();
        final newer = utf8.encode('a newer zip');
        return fast(
          _Fetcher(sums: '${Sha256.hex(newer)}  $_asset\n', archive: newer),
        );
      }

      test(
        'a program running inside the folder: the update goes file by file',
        () async {
          final update = await installedFirst();
          final busy = await Process.start('powershell', [
            '-NoProfile',
            '-Command',
            'Start-Sleep 60',
          ], workingDirectory: p.join(config.path, 'xcross', 'bin'));
          try {
            await Future<void>.delayed(const Duration(milliseconds: 1500));
            await update.install();
            expect(
              update.installed!['sha256'],
              Sha256.hex(utf8.encode('a newer zip')),
            );
            expect(update.executable, isNotNull);
          } finally {
            busy.kill();
            await busy.exitCode;
          }
        },
        skip: Platform.isWindows ? false : 'Windows locking only',
      );

      test(
        'a file held open: nothing changes and the message names the file',
        () async {
          final update = await installedFirst();
          final held = File(p.join(config.path, 'xcross', 'bin', 'xcross.exe'))
              .openSync();
          try {
            await expectLater(update.install(), _error('xcross.exe'));
            expect(
              update.installed!['sha256'],
              hash,
              reason: 'old marker kept',
            );
            expect(update.executable, isNotNull, reason: 'old engine kept');
          } finally {
            held.closeSync();
          }
        },
        skip: Platform.isWindows ? false : 'Windows locking only',
      );
    });

    test(
      'developer override: a local archive installs with no public release',
      () async {
        final local = File(p.join(config.path, 'local.zip'))
          ..writeAsBytesSync(bytes);
        final fetcher = _Fetcher(sums: '', archive: const []);
        final result = await installer(
          fetcher,
          _tar(),
        ).install(localArchive: local);
        expect(fetcher.requests, isEmpty, reason: 'no network');
        expect(result.sha256, hash);
        expect(File(result.executable).existsSync(), isTrue);
        expect(local.existsSync(), isTrue, reason: 'never deletes the archive');
      },
    );
  });

  group('update check', () {
    String sumsFor(String sha) => '$sha  $_asset\n';
    final newer = 'b' * 64;

    test('nothing installed by the app: not known, no network', () async {
      final fetcher = _Fetcher(sums: sumsFor(newer), archive: bytes);
      expect(
        await installer(fetcher, _tar()).checkForUpdate(),
        EngineUpdateStatus.unknown,
      );
      expect(fetcher.requests, isEmpty);
    });

    test('the installed release is the latest: up to date', () async {
      final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes);
      final engine = installer(fetcher, _tar());
      await engine.install();
      expect(await engine.checkForUpdate(), EngineUpdateStatus.upToDate);
    });

    test('a new release lists another archive: update available', () async {
      final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes);
      final engine = installer(fetcher, _tar());
      await engine.install();
      fetcher.sums = sumsFor(newer);
      expect(await engine.checkForUpdate(), EngineUpdateStatus.available);
      expect(
        fetcher.requests.last,
        endsWith('/SHA256SUMS.txt'),
        reason: 'only the small checksums file is read',
      );
    });

    test(
      'offline, or the release does not list this archive: not known',
      () async {
        final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes);
        final engine = installer(fetcher, _tar());
        await engine.install();
        fetcher.sums = '${'c' * 64}  xcross-linux-x64.tar.gz\n';
        expect(await engine.checkForUpdate(), EngineUpdateStatus.unknown);
        expect(
          await installer(_OfflineFetcher(), _tar()).checkForUpdate(),
          EngineUpdateStatus.unknown,
        );
      },
    );

    test("a developer's local archive is never compared", () async {
      final local = File(p.join(config.path, 'local.zip'))
        ..writeAsBytesSync(bytes);
      final fetcher = _Fetcher(sums: sumsFor(newer), archive: bytes);
      final engine = installer(fetcher, _tar());
      await engine.install(localArchive: local);
      expect(await engine.checkForUpdate(), EngineUpdateStatus.unknown);
      expect(fetcher.requests, isEmpty);
      expect(fetcher.redirectsAsked, isEmpty);
    });

    test(
      'the install downloads one tagged release and records its version',
      () async {
        final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes)
          ..latest = 'v2.0.9-xs.6';
        final engine = installer(fetcher, _tar());
        await engine.install();
        expect(fetcher.requests, [
          endsWith('/releases/download/v2.0.9-xs.6/SHA256SUMS.txt'),
          endsWith('/releases/download/v2.0.9-xs.6/$_asset'),
        ]);
        expect(engine.installed!['version'], 'v2.0.9-xs.6');
      },
    );

    test('by version: only a higher release is an update', () async {
      final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes)
        ..latest = 'v2.0.9-xs.6';
      final engine = installer(fetcher, _tar());
      await engine.install();
      fetcher
        ..requests.clear()
        // The same release with rebuilt archives is not an update.
        ..sums = sumsFor(newer);
      expect(await engine.checkForUpdate(), EngineUpdateStatus.upToDate);
      expect(
        fetcher.requests,
        isEmpty,
        reason: 'the version is enough; no checksums are read',
      );
      fetcher.latest = 'v2.0.9-xs.5'; // the newest release was withdrawn
      expect(await engine.checkForUpdate(), EngineUpdateStatus.upToDate);
      fetcher.latest = 'v2.0.9-xs.7';
      expect(await engine.checkForUpdate(), EngineUpdateStatus.available);
    });

    test('version unknown on either side: back to the checksum', () async {
      final fetcher = _Fetcher(sums: sumsFor(hash), archive: bytes)
        ..latest = 'v2.0.9-xs.6';
      final engine = installer(fetcher, _tar());
      await engine.install();
      fetcher
        ..latest = null
        ..sums = sumsFor(newer);
      expect(await engine.checkForUpdate(), EngineUpdateStatus.available);
      fetcher.latest = 'unreleased';
      expect(await engine.checkForUpdate(), EngineUpdateStatus.available);
      // An install from before versions were recorded asks no redirect.
      final old = _Fetcher(sums: sumsFor(hash), archive: bytes);
      final legacy = installer(old, _tar());
      await legacy.install();
      old.latest = 'v9.9.9-xs.9';
      expect(await legacy.checkForUpdate(), EngineUpdateStatus.upToDate);
      expect(old.redirectsAsked, hasLength(1), reason: 'only the install');
    });
  });
}

/// A machine with no internet.
class _OfflineFetcher implements ReleaseFetcher {
  @override
  Future<String> getText(Uri uri) =>
      Future.error(const SocketException('no route to host'));

  @override
  Future<void> download(
    Uri uri,
    File destination, {
    void Function(int received, int? total)? progress,
  }) => Future.error(const SocketException('no route to host'));

  @override
  Future<Uri?> redirectOf(Uri uri) =>
      Future.error(const SocketException('no route to host'));
}
