// lines, the tool probe, the Xcode.xip finder, Studio's own updater.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/engine/sha256.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/setup/downloader.dart';
import 'package:xeasy_studio/src/setup/installer_runner.dart';
import 'package:xeasy_studio/src/setup/setup_tools.dart';
import 'package:xeasy_studio/src/setup/studio_updater.dart';
import 'package:xeasy_studio/src/setup/tool_probe.dart';
import 'package:xeasy_studio/src/setup/xip_finder.dart';

import 'setup_fakes.dart';

/// A host whose saved environment adds nothing (no registry in tests).
class _Host extends LinuxHost {
  const _Host();
}

void main() {
  group('installer command lines', () {
    test('arguments with spaces or quotes are quoted by the MSVC rules', () {
      expect(
        WindowsInstallerRunner.commandLine(['/quiet', 'A=1']),
        '/quiet A=1',
      );
      expect(
        WindowsInstallerRunner.commandLine([r'C:\Program Files\x\']),
        r'"C:\Program Files\x\\"',
      );
      expect(WindowsInstallerRunner.commandLine(['say "hi"']), r'"say \"hi\""');
      expect(WindowsInstallerRunner.commandLine(['']), '""');
    });

    test('PowerShell strings double their single quotes', () {
      expect(WindowsInstallerRunner.quote("it's"), "'it''s'");
    });

    test('an .msi goes through msiexec /i, an .exe runs itself', () {
      final msi = WindowsInstallerRunner.startLine(
        File(r'C:\dl\LLVM 23.msi'),
        const ['/quiet'],
      );
      expect(msi, startsWith("Start-Process -FilePath 'msiexec.exe'"));
      expect(
        msi,
        contains("-ArgumentList '/i \"C:\\dl\\LLVM 23.msi\" /quiet'"),
      );
      expect(msi, endsWith('-Wait -PassThru'));
      final exe = WindowsInstallerRunner.startLine(
        File(r"C:\dl\o'brien\py.exe"),
        const ['/quiet', 'InstallAllUsers=0'],
      );
      expect(exe, contains(r"-FilePath 'C:\dl\o''brien\py.exe'"));
      expect(exe, contains("-ArgumentList '/quiet InstallAllUsers=0'"));
    });

    test('a signature matches its publisher only when valid', () {
      const valid = SignatureCheck(
        status: 'Valid',
        subject: 'CN=Apple Inc., O=Apple Inc., C=US',
      );
      expect(valid.matches('O=Apple Inc.'), isTrue);
      expect(valid.matches('O=Microsoft Corporation'), isFalse);
      const bad = SignatureCheck(
        status: 'HashMismatch',
        subject: 'O=Apple Inc.',
      );
      expect(bad.matches('O=Apple Inc.'), isFalse);
    });
  });

  group('the Windows tool probe', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('studio-probe-'));
    tearDown(() => root.deleteSync(recursive: true));

    File touch(String relative) => File(p.join(root.path, relative))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');

    WindowsToolProbe probe(
      Map<String, (int, String)> replies, {
      Map<String, String> env = const {},
    }) => WindowsToolProbe(
      host: const _Host(),
      environment: {'PATH': '', ...env},
      runner: (exe, args, _) async =>
          replies[p.basename(exe).toLowerCase()] ?? (1, ''),
    );

    test(
      'Swift from the per-user toolchain folder, with its version',
      () async {
        touch(r'Programs\Swift\Toolchains\6.4.2+Asserts\usr\bin\swift.exe');
        final found = await probe(
          {'swift.exe': (0, 'Swift version 6.4.2 (swift-6.4.2-RELEASE)')},
          env: {'LOCALAPPDATA': root.path},
        ).find(SetupToolId.swift);
        expect(found.found, isTrue);
        expect(found.version, '6.4.2');
      },
    );

    test('LLVM in Program Files needs ld64.lld beside clang and 20+', () async {
      touch(r'LLVM\bin\clang.exe');
      final noLld = await probe(
        {'clang.exe': (0, 'clang version 23.1.4')},
        env: {'ProgramFiles': root.path},
      ).find(SetupToolId.llvm);
      expect(noLld.found, isFalse);
      touch(r'LLVM\bin\ld64.lld.exe');
      final old = await probe(
        {'clang.exe': (0, 'clang version 18.1.8')},
        env: {'ProgramFiles': root.path},
      ).find(SetupToolId.llvm);
      expect(old.found, isFalse);
      expect(old.detail, contains('too old'));
      final good = await probe(
        {'clang.exe': (0, 'clang version 23.1.4')},
        env: {'ProgramFiles': root.path},
      ).find(SetupToolId.llvm);
      expect(good.version, '23.1.4');
    });

    test(
      'Python 3.9+ from the per-user install; pymobiledevice3 from pip',
      () async {
        touch(r'Programs\Python\Python314\python.exe');
        final replies = {'python.exe': (0, 'C:\\py\\python.exe\n3.14.0\n')};
        final python = await probe(
          replies,
          env: {'LOCALAPPDATA': root.path},
        ).find(SetupToolId.python);
        expect(python.version, '3.14.0');
        expect(python.path, r'C:\py\python.exe');
        final old = await probe(
          {'python.exe': (0, 'C:\\py\\python.exe\n3.8.10\n')},
          env: {'LOCALAPPDATA': root.path},
        ).find(SetupToolId.python);
        expect(old.found, isFalse);
      },
    );

    test('AC-045-GIT Git counts only on PATH, with its version', () async {
      touch(r'Git\cmd\git.exe');
      final notOnPath = await probe(
        {'git.exe': (0, 'git version 2.56.1.windows.1')},
        env: {'ProgramFiles': root.path},
      ).find(SetupToolId.git);
      expect(notOnPath.found, isFalse);
      expect(notOnPath.detail, contains('not on PATH'));
      final onPath = await probe(
        {'git.exe': (0, 'git version 2.56.1.windows.1')},
        env: {'PATH': p.join(root.path, 'Git', 'cmd')},
      ).find(SetupToolId.git);
      expect(onPath.found, isTrue);
      expect(onPath.version, '2.56.1');
      final none = await probe(const {}).find(SetupToolId.git);
      expect(none.found, isFalse);
      expect(none.detail, isNull);
    });

    test('pymobiledevice3 reads its version from pip show', () async {
      touch(r'Programs\Python\Python314\python.exe');
      final found = await WindowsToolProbe(
        host: const _Host(),
        environment: {'PATH': '', 'LOCALAPPDATA': root.path},
        runner: (exe, args, _) async => args.contains('pip')
            ? (0, 'Name: pymobiledevice3\r\nVersion: 11.49.1\r\nSummary: x\r\n')
            : (0, 'C:\\py\\python.exe\n3.14.0\n'),
      ).find(SetupToolId.pymobiledevice3);
      expect(found.found, isTrue);
      expect(found.version, '11.49.1');
    });

    test('the Microsoft Store python alias is not Python', () {
      final apps = Directory(p.join(root.path, 'WindowsApps'))..createSync();
      File(p.join(apps.path, 'python.exe')).writeAsStringSync('x');
      expect(
        WindowsToolProbe.onPath({'PATH': apps.path}, 'python.exe'),
        isNull,
      );
    });
  }, skip: !Platform.isWindows ? 'Requires Windows filesystem paths' : false);

  test('Xcode.xip files in Downloads, newest first', () {
    final dir = Directory.systemTemp.createTempSync('studio-xip-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final old = File(p.join(dir.path, 'Xcode_26.xip'))..writeAsStringSync('a');
    old.setLastModifiedSync(DateTime(2026, 1, 1));
    File(p.join(dir.path, 'xcode_27.1.XIP')).writeAsStringSync('b');
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('c');
    final found = xcodeXipsIn(dir.path);
    expect(found.map((f) => p.basename(f.path)), [
      'xcode_27.1.XIP',
      'Xcode_26.xip',
    ]);
    expect(xcodeXipsIn(p.join(dir.path, 'missing')), isEmpty);
    expect(xcodeXipsIn(null), isEmpty);
  });

  test('SpeedMeter reports bytes per second over a few seconds', () {
    var now = DateTime(2026);
    final meter = SpeedMeter(clock: () => now);
    expect(meter.add(0), isNull);
    now = now.add(const Duration(seconds: 2));
    expect(meter.add(2000000), 1000000);
  });

  group('Update XEasy Studio', () {
    late Directory work;
    setUp(() => work = Directory.systemTemp.createTempSync('studio-update-'));
    tearDown(() => work.deleteSync(recursive: true));

    StudioUpdater updater(
      _Api api, {
      List<List<String>>? started,
      List<bool>? quit,
      Future<void> Function()? openDownloadPage,
    }) => StudioUpdater(
      api: api,
      currentVersion: '1.0.0',
      workDirectory: work.path,
      downloader: FakeDownloader(),
      startInstaller: (exe, args) async {
        started?.add([exe, ...args]);
        return true;
      },
      quit: () async => quit?.add(true),
      openDownloadPage: openDownloadPage,
    );

    test('a newer published version is offered; the same one is not', () async {
      final same = updater(_Api('1.0.0'));
      await same.check();
      expect(same.available, isNull);
      final newer = updater(_Api('1.1.0'));
      await newer.check();
      expect(newer.available?.version, '1.1.0');
    });

    test('the same version written another way, or an older release, is no '
        'update', () async {
      for (final published in [
        'v1.0.0',
        ' 1.0.0 ',
        '1.0.0+7',
        '1.0',
        '0.9.9',
      ]) {
        final u = updater(_Api(published));
        await u.check();
        expect(u.available, isNull, reason: published);
      }
    });

    test('isNewerVersion compares dotted numbers part by part', () {
      expect(isNewerVersion('2.0.1', '1.3.0'), isTrue);
      expect(isNewerVersion('1.10.0', '1.9.0'), isTrue);
      expect(isNewerVersion('1.0.1', '1.0'), isTrue);
      expect(isNewerVersion('v2.0.1', '2.0.1'), isFalse);
      expect(isNewerVersion('2.0.1+3', '2.0.1+9'), isFalse);
      expect(isNewerVersion('1.9.0', '1.10.0'), isFalse);
      // Not a dotted number on one side: any difference counts.
      expect(isNewerVersion('nightly', '1.0.0'), isTrue);
      expect(isNewerVersion('nightly', 'nightly'), isFalse);
    });

    test(
      'install: download, SHA-256, start the installer silently, close',
      () async {
        final started = <List<String>>[];
        final quit = <bool>[];
        final u = updater(
          _Api('1.1.0', sha256: Sha256.hex(fakeInstallerBytes)),
          started: started,
          quit: quit,
        );
        await u.check();
        expect(await u.install(), isTrue);
        expect(started.single.first, endsWith('XEasyStudio-Setup.exe'));
        expect(started.single, containsAll(['/SILENT', '/SUPPRESSMSGBOXES']));
        expect(quit, [true]);
      },
    );

    test(
      'a wrong SHA-256 or none: nothing runs and the user is told',
      () async {
        final started = <List<String>>[];
        final wrong = updater(
          _Api('1.1.0', sha256: '0' * 64),
          started: started,
        );
        await wrong.check();
        expect(await wrong.install(), isFalse);
        expect(wrong.error, contains('does not match'));
        final none = updater(_Api('1.1.0'), started: started);
        await none.check();
        expect(await none.install(), isFalse);
        expect(none.error, contains('no SHA-256'));
        expect(started, isEmpty);
      },
    );

    test('the release service is asked for this platform only', () {
      Uri endpoint(String? platform) =>
          (platform == null
                  ? SupabaseReleaseApi(
                      baseUrl: Uri.parse('https://x.supabase.co/'),
                      publishableKey: 'k',
                    )
                  : SupabaseReleaseApi(
                      baseUrl: Uri.parse('https://x.supabase.co/'),
                      publishableKey: 'k',
                      platform: platform,
                    ))
              .endpoint;
      expect(
        endpoint('linux').toString(),
        'https://x.supabase.co/functions/v1/public-release?platform=linux',
      );
      expect(endpoint(null).queryParameters['platform'], 'windows');
    });

    test(
      'Linux: Download opens the website; nothing is downloaded, run or closed',
      () async {
        final started = <List<String>>[];
        final quit = <bool>[];
        var opened = 0;
        final u = updater(
          _Api('1.1.0', sha256: Sha256.hex(fakeInstallerBytes)),
          started: started,
          quit: quit,
          openDownloadPage: () async => opened++,
        );
        expect(u.installsItself, isFalse);
        await u.check();
        expect(await u.install(), isTrue);
        expect(opened, 1);
        expect(started, isEmpty);
        expect(quit, isEmpty);
        expect(u.busy, isFalse);
        expect(
          Directory(p.join(work.path, 'studio')).existsSync(),
          isFalse,
          reason: 'no download on Linux',
        );

        final broken = updater(
          _Api('1.1.0'),
          openDownloadPage: () async =>
              throw const FileSystemException('no browser'),
        );
        await broken.check();
        expect(await broken.install(), isFalse);
        expect(broken.error, contains('download page could not be opened'));
      },
    );

    test('a release reply is read strictly', () {
      expect(StudioRelease.fromJson({'ok': false}), isNull);
      final r = StudioRelease.fromJson(
        jsonDecode(
          '{"ok":true,"version":"2.0","fileName":"../x/Setup.exe",'
          '"sizeBytes":5,"sha256":"${'A' * 64}","url":"http://insecure"}',
        ),
      )!;
      expect(r.fileName, 'Setup.exe', reason: 'no folders from the server');
      expect(r.sha256, 'a' * 64);
      expect(r.url, isNull, reason: 'https only');
    });
  });
}

class _Api implements ReleaseApi {
  _Api(this.version, {this.sha256});
  final String version;
  final String? sha256;

  StudioRelease get _release => StudioRelease(
    version: version,
    fileName: 'XEasyStudio-Setup.exe',
    sizeBytes: fakeInstallerBytes.length,
    sha256: sha256,
    url: Uri.parse('https://files.example/XEasyStudio-Setup.exe'),
  );

  @override
  Future<StudioRelease?> current() async => _release;

  @override
  Future<StudioRelease?> downloadLink() async => _release;
}
