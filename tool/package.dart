// Builds a portable XCross Studio folder and archive for this host:
//
//   dist/xcross-studio-<os>-x64/
//     <product name>.exe (Windows) or xeasy_studio + Flutter runtime files
//     NOTICE.txt
// program that Studio installs at the pinned version. So this needs no CLI
//
//   dart run tool/package.dart [--skip-gui] [--product-name=<name>]
//       [--output-name=<folder-name>]
//       [--licence-url=<https://...>] [--buy-url=<https://...>] [--build-date=YYYY-MM-DD]
//       [--app-version=<release version, also the installer's /DAppVersion>]
//       (SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY come from the environment or
//       --supabase-url= / --supabase-key=)
//
// Release builds need the licence service: LICENCE_URL (or --licence-url) and LICENCE_BUY_URL
// (or --buy-url). BUILD_DATE is always passed (today, UTC, unless --build-date is given): a build
//
// The product name (window title, file properties, desktop entry) is one value:
// --product-name, else the PRODUCT_NAME environment variable, else today's
import 'dart:io';

import 'package:path/path.dart' as p;

const _defaultProductName = 'XEasy Studio';

/// The user-visible product name for this build.
String productNameFrom(List<String> args, Map<String, String> environment) {
  for (final arg in args) {
    if (arg.startsWith('--product-name=')) {
      final value = arg.substring('--product-name='.length).trim();
      if (value.isNotEmpty) return value;
    }
  }
  final fromEnv = environment['PRODUCT_NAME']?.trim() ?? '';
  return fromEnv.isNotEmpty ? fromEnv : _defaultProductName;
}

/// The exe Flutter builds on Windows (BINARY_NAME in windows/CMakeLists.txt).
/// `flutter run` needs that name, so only the package renames it.
const windowsBuiltExe = 'xeasy_studio.exe';

/// The app's file name in a Windows package: the product name, such as
/// `XEasy Studio.exe`, without characters Windows does not allow in a name.
String windowsExeName(String productName) {
  final name = productName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '').trim();
  return '${name.isEmpty ? _defaultProductName : name}.exe';
}

/// The `--dart-define` values the licence code reads (LicenceConfig.fromEnvironment).
///
/// BUILD_DATE is always present (a valid `--build-date=`, else [now] in UTC), because a build
/// without it has no perpetual fallback. LICENCE_URL must be https (or http to this machine);
/// LICENCE_BUY_URL http(s). A missing or invalid URL is left out, which leaves licensing
/// unconfigured in the app; [warnings] says so, for the build log.
List<String> licenceDefines(
  List<String> args,
  Map<String, String> environment,
  DateTime now, {
  List<String>? warnings,
}) {
  String pick(String flag, String envKey) {
    for (final arg in args) {
      if (arg.startsWith('--$flag=')) {
        final v = arg.substring(flag.length + 3).trim();
        if (v.isNotEmpty) return v;
      }
    }
    return environment[envKey]?.trim() ?? '';
  }

  bool web(String raw, {bool httpsOnly = false}) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasAuthority) return false;
    if (uri.scheme == 'https') return true;
    if (httpsOnly) {
      return const {'localhost', '127.0.0.1', '::1'}.contains(uri.host) &&
          uri.scheme == 'http';
    }
    return uri.scheme == 'http';
  }

  final defines = <String>[];
  final raw = pick('build-date', 'BUILD_DATE');
  // A date-only value is that calendar day in UTC, never shifted by the local time zone.
  final date =
      DateTime.tryParse(
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw) ? '${raw}T00:00:00Z' : raw,
      )?.toUtc() ??
      now.toUtc();
  defines.add(
    '--dart-define=BUILD_DATE=${date.toIso8601String().substring(0, 10)}',
  );

  final licenceUrl = pick('licence-url', 'LICENCE_URL');
  if (web(licenceUrl, httpsOnly: true)) {
    defines.add('--dart-define=LICENCE_URL=$licenceUrl');
  } else {
    warnings?.add(
      'LICENCE_URL is ${licenceUrl.isEmpty ? 'not set' : 'not an https URL'}: '
      'this build cannot check licences (Free plan only).',
    );
  }
  final buyUrl = pick('buy-url', 'LICENCE_BUY_URL');
  if (web(buyUrl)) {
    defines.add('--dart-define=LICENCE_BUY_URL=$buyUrl');
  } else {
    warnings?.add(
      'LICENCE_BUY_URL is ${buyUrl.isEmpty ? 'not set' : 'not a web URL'}: '
      'the "Buy a pass" button will be missing.',
    );
  }
  // spec 045: the version the owner gives this build's release on upload;
  // "Update XEasy Studio" offers any other published version.
  final appVersion = pick('app-version', 'APP_VERSION');
  if (RegExp(r'^[0-9A-Za-z][0-9A-Za-z.+-]{0,40}$').hasMatch(appVersion)) {
    defines.add('--dart-define=APP_VERSION=$appVersion');
  } else {
    warnings?.add(
      'APP_VERSION is ${appVersion.isEmpty ? 'not set' : 'not a version'}: '
      'this build will not offer Studio updates. Pass --app-version=<the '
      'version you give the release when uploading it>.',
    );
  }
  // Sign-in (spec 037): the Supabase project's URL and publishable key. Both are
  // public by design; the secret/service-role key is never a build value.
  final supabaseUrl = pick('supabase-url', 'SUPABASE_URL');
  final supabaseKey = pick('supabase-key', 'SUPABASE_PUBLISHABLE_KEY');
  if (web(supabaseUrl, httpsOnly: true) && supabaseKey.isNotEmpty) {
    defines
      ..add('--dart-define=SUPABASE_URL=$supabaseUrl')
      ..add('--dart-define=SUPABASE_PUBLISHABLE_KEY=$supabaseKey');
  } else {
    warnings?.add(
      'SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY are not set: this build has no '
      'sign-in screen.',
    );
  }
  return defines;
}

/// Why [studioDir] is not an apps/studio folder, or null when it is.
String? studioFolderProblem(String studioDir) {
  for (final file in ['pubspec.yaml', p.join('lib', 'main.dart')]) {
    if (!File(p.join(studioDir, file)).existsSync()) {
      return 'Run this from apps/studio ($file was not found in $studioDir).';
    }
  }
  return null;
}

/// NOTICE.txt shipped next to the app. The app is a commercial product; only the bundled
/// xcross command-line engine (and its source) is AGPL-3.0.
String noticeText(String productName) =>
    '$productName is a commercial product (a free plan and paid Pro passes). '
    'Its licence terms are those you accept when you start a trial or buy a pass.\n'
    'It uses the xcross command-line engine, which is free software under the '
    'GNU AGPL-3.0. $productName does not include the engine: it installs it as '
    'a separate command-line program at a fixed version and starts it. Its '
    'corresponding source, including our changes: '
    'https://github.com/Abdelrahman1atef/xcross-studio '
    '(a fork of xcross, https://github.com/arxdeus/xcross).\n'
    'Not affiliated with or endorsed by Apple Inc. No Apple software is '
    'included: you provide your own Xcode/SDK and developer disk images.\n'
    'pymobiledevice3 (GPL-3.0) is installed separately and run as a '
    'subprocess.\n'
    'The code editor, terminal and version control use these open-source '
    'libraries, each under its own licence (the licence texts are included '
    'with the app): re_editor, re_highlight, xterm, flutter_pty, equatable, '
    'isolate_contactor, isolate_manager and zmodem (MIT); watcher, ffi, '
    'convert and yaml (BSD-3-Clause); diff_match_patch and quiver '
    '(Apache-2.0).\n'
    'The IDE runs git, the Flutter SDK and the Dart SDK installed on this PC; '
    'none of them is included.\n';

/// The Debian control file's text fields (no "contributors", no free-software claim).
String debianDescription() =>
    'Description: Build, sign, install and debug Flutter iOS apps on a real iPhone\n'
    ' Desktop app. It installs the xcross command-line engine at a fixed '
    'version.\n'
    ' Not affiliated with Apple. Install pymobiledevice3 separately '
    '(pipx install pymobiledevice3).\n';

/// The Linux app id (APPLICATION_ID in linux/CMakeLists.txt). The desktop
/// matches the running window to `<id>.desktop` and finds the icon by this
/// name, so the app shows its own icon in the menu, dock and app switcher.
const linuxAppId = 'dev.xcrossstudio.xeasy_studio';

/// The Debian package: `sudo apt install ./<file>.deb`, `sudo apt remove
/// xeasy-studio`. Installed under /opt/xeasy-studio, started as `xeasy-studio`.
const debianPackage = 'xeasy-studio';

/// The package name earlier Linux builds used; the new package replaces it.
const oldDebianPackage = 'xcross-studio';

/// The app menu entry for [productName], starting [exec].
String desktopEntry(String productName, {required String exec}) =>
    '[Desktop Entry]\n'
    'Type=Application\n'
    'Name=$productName\n'
    'Comment=Build, sign, install and debug Flutter iOS apps on a real iPhone\n'
    'Exec=$exec\n'
    'Icon=$linuxAppId\n'
    'Terminal=false\n'
    'Categories=Development;IDE;\n'
    'Keywords=iOS;iPhone;Flutter;IPA;\n'
    'StartupNotify=true\n'
    'StartupWMClass=$linuxAppId\n';

/// [appVersion] as a Debian version apt can compare, or null when it cannot
/// be one. A pre-release (`1.2.0-beta.1`) sorts before its release (`~`).
String? debianVersion(String appVersion) {
  final version = appVersion.replaceFirst('-', '~');
  return RegExp(r'^[0-9][A-Za-z0-9.+~]*$').hasMatch(version) ? version : null;
}

/// DEBIAN/control for [version]; [installedKiB] is the unpacked size.
String debianControl({
  required String version,
  required int installedKiB,
  required String productName,
}) =>
    'Package: $debianPackage\n'
    'Version: $version\n'
    'Section: devel\n'
    'Priority: optional\n'
    'Architecture: amd64\n'
    'Installed-Size: $installedKiB\n'
    'Maintainer: $productName <xeasystudio@gmail.com>\n'
    'Homepage: https://xeasystudio.vercel.app\n'
    'Depends: libgtk-3-0t64 | libgtk-3-0, usbmuxd\n'
    'Recommends: pipx\n'
    'Conflicts: $oldDebianPackage\n'
    'Replaces: $oldDebianPackage\n'
    '${debianDescription()}';

Future<void> main(List<String> args) async {
  final studio = Directory.current.path;
  final productName = productNameFrom(args, Platform.environment);
  stdout.writeln('Product name: $productName');
  final repo = p.normalize(p.join(studio, '..', '..'));
  final problem = studioFolderProblem(studio);
  if (problem != null) {
    stderr.writeln(problem);
    exit(64);
  }
  final windows = Platform.isWindows;
  final os = windows ? 'windows' : 'linux';
  final outputNames = args.where((arg) => arg.startsWith('--output-name='));
  final name = outputNames.isEmpty
      ? 'xcross-studio-$os-x64'
      : outputNames.last.substring('--output-name='.length);
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$').hasMatch(name)) {
    stderr.writeln('--output-name must be a simple folder name.');
    exit(64);
  }

  if (!args.contains('--skip-gui')) {
    final warnings = <String>[];
    final licence = licenceDefines(
      args,
      Platform.environment,
      DateTime.now(),
      warnings: warnings,
    );
    for (final w in warnings) {
      stderr.writeln('WARNING: $w');
    }
    await _run(
      'flutter',
      [
        'build',
        os,
        '--release',
        '--dart-define=PRODUCT_NAME=$productName',
        ...licence,
      ],
      studio,
      environment: {'PRODUCT_NAME': productName}, // read by the runner CMake
    );
  }

  final gui = windows
      ? p.join(studio, 'build', 'windows', 'x64', 'runner', 'Release')
      : p.join(studio, 'build', 'linux', 'x64', 'release', 'bundle');
  if (!Directory(gui).existsSync()) {
    stderr.writeln('Missing build output: $gui');
    exit(1);
  }

  final dist = p.join(repo, 'dist');
  final out = p.join(dist, name);
  if (Directory(out).existsSync()) Directory(out).deleteSync(recursive: true);
  _copy(gui, out);
  if (windows) {
    final exe = windowsExeName(productName);
    if (exe.toLowerCase() != windowsBuiltExe) {
      File(p.join(out, windowsBuiltExe)).renameSync(p.join(out, exe));
    }
  }
  File(p.join(out, 'NOTICE.txt')).writeAsStringSync(noticeText(productName));

  final archive = windows ? '$name.zip' : '$name.tar.gz';
  final archivePath = p.join(dist, archive);
  if (File(archivePath).existsSync()) File(archivePath).deleteSync();
  // bsdtar (Windows 10+) writes zip with -a; GNU tar writes .tar.gz.
  await _run(
    'tar',
    windows ? ['-a', '-c', '-f', archive, name] : ['-czf', archive, name],
    dist,
  );
  stdout.writeln('Packaged: $out');
  stdout.writeln('Archive:  $archivePath');

  if (!windows) {
    final version = Platform.environment['XCROSS_STUDIO_VERSION'] ?? '0.1.0';
    await _debian(studio, dist, out, version, productName);
    final appimagetool = Platform.environment['APPIMAGETOOL'];
    if (appimagetool == null || appimagetool.isEmpty) {
      stdout.writeln('AppImage: skipped (set APPIMAGETOOL to appimagetool).');
    } else {
      await _appImage(studio, dist, out, appimagetool, productName);
    }
  }
}

/// `dist/xeasy-studio_<version>_amd64.deb`, installed like any Linux app: the
/// folder under /opt/xeasy-studio, the `xeasy-studio` command, the app menu
/// entry and the icon. apt installs GTK and usbmuxd with it, updates it in
/// place from a newer file and removes it with `apt remove`.
Future<void> _debian(
  String studio,
  String dist,
  String folder,
  String appVersion,
  String productName,
) async {
  final version = debianVersion(appVersion);
  if (version == null) {
    stderr.writeln('"$appVersion" cannot be a Debian package version.');
    exit(64);
  }
  final root = p.join(dist, 'deb-root');
  if (Directory(root).existsSync()) Directory(root).deleteSync(recursive: true);
  _copy(folder, p.join(root, 'opt', debianPackage));
  final bin = Directory(p.join(root, 'usr', 'bin'))
    ..createSync(recursive: true);
  Link(p.join(bin.path, debianPackage))
      .createSync('/opt/$debianPackage/xeasy_studio');
  final share = p.join(root, 'usr', 'share');
  File(p.join(share, 'applications', '$linuxAppId.desktop'))
    ..createSync(recursive: true)
    ..writeAsStringSync(desktopEntry(productName, exec: debianPackage));
  _copyIcons(studio, p.join(share, 'icons', 'hicolor'));
  // Plain modes whatever the build machine (umask, files from a Windows
  // drive): folders 755, files 644, the program 755.
  await _run('chmod', ['-R', 'u=rwX,go=rX', 'deb-root'], dist);
  await _run('find', [
    'deb-root',
    '-type',
    'f',
    '-exec',
    'chmod',
    '644',
    '{}',
    '+',
  ], dist);
  await _run('chmod', [
    '755',
    p.join('deb-root', 'opt', debianPackage, 'xeasy_studio'),
  ], dist);
  var bytes = 0;
  for (final f in Directory(root).listSync(recursive: true)) {
    if (f is File) bytes += f.lengthSync();
  }
  final control = Directory(p.join(root, 'DEBIAN'))..createSync();
  File(p.join(control.path, 'control')).writeAsStringSync(
    debianControl(
      version: version,
      installedKiB: (bytes + 1023) ~/ 1024,
      productName: productName,
    ),
  );
  final deb = '${debianPackage}_${version}_amd64.deb';
  // xz: every apt-based system reads it (newer dpkg defaults to zstd).
  await _run('dpkg-deb', [
    '--build',
    '--root-owner-group',
    '-Zxz',
    'deb-root',
    deb,
  ], dist);
  Directory(root).deleteSync(recursive: true);
  stdout.writeln('Debian:   ${p.join(dist, deb)}');
  stdout.writeln('Install:  sudo apt install ./$deb');
}

/// The app icon in the [hicolor] theme folder: 256 px and scalable, both
/// named [linuxAppId] (the desktop entry's `Icon=`).
void _copyIcons(String studio, String hicolor) {
  final brand = p.join(studio, 'assets', 'brand');
  for (final (size, source, ext) in [
    ('256x256', 'app-icon.png', 'png'),
    ('scalable', 'app-icon.svg', 'svg'),
  ]) {
    final target = p.join(hicolor, size, 'apps', '$linuxAppId.$ext');
    Directory(p.dirname(target)).createSync(recursive: true);
    File(p.join(brand, source)).copySync(target);
  }
}

/// `dist/xcross-studio-x86_64.AppImage` built with [appimagetool].
Future<void> _appImage(
  String studio,
  String dist,
  String folder,
  String appimagetool,
  String productName,
) async {
  final appDir = p.join(dist, 'XCrossStudio.AppDir');
  if (Directory(appDir).existsSync()) {
    Directory(appDir).deleteSync(recursive: true);
  }
  _copy(folder, appDir);
  File(p.join(appDir, '$linuxAppId.desktop'))
      .writeAsStringSync(desktopEntry(productName, exec: 'xeasy_studio'));
  File(p.join(studio, 'assets', 'brand', 'app-icon.png'))
      .copySync(p.join(appDir, '$linuxAppId.png'));
  final appRun = File(p.join(appDir, 'AppRun'))
    ..writeAsStringSync(
      '#!/bin/sh\n'
      'HERE="\$(dirname "\$(readlink -f "\$0")")"\n'
      'exec "\$HERE/xeasy_studio" "\$@"\n',
    );
  await _run('chmod', ['+x', appRun.path], dist);
  await _run(
    appimagetool,
    ['--no-appstream', appDir, 'xcross-studio-x86_64.AppImage'],
    dist,
    environment: const {'ARCH': 'x86_64', 'APPIMAGE_EXTRACT_AND_RUN': '1'},
  );
  Directory(appDir).deleteSync(recursive: true);
  stdout.writeln('AppImage: ${p.join(dist, 'xcross-studio-x86_64.AppImage')}');
}

Future<void> _run(
  String executable,
  List<String> args,
  String cwd, {
  Map<String, String>? environment,
}) async {
  stdout.writeln('\$ $executable ${args.join(' ')}   (in $cwd)');
  final process = await Process.start(
    executable,
    args,
    workingDirectory: cwd,
    environment: environment,
    runInShell: Platform.isWindows,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) {
    stderr.writeln('$executable failed with exit code $code');
    exit(code);
  }
}

void _copy(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final entity in Directory(from).listSync(recursive: true)) {
    final target = p.join(to, p.relative(entity.path, from: from));
    if (entity is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      Directory(p.dirname(target)).createSync(recursive: true);
      entity.copySync(target);
    }
  }
}
