import 'package:path/path.dart' as p;

/// How the GUI starts xcross: an executable plus fixed leading arguments.
class XcrossInvocation {
  const XcrossInvocation(this.executable, [this.prefixArguments = const []]);

  /// An installed or compiled xcross (`xcross` on PATH by default).
  const XcrossInvocation.binary([String path = 'xcross']) : this(path);
  XcrossInvocation.fromSource(String repoRoot, {p.Context? context})
    : this('dart', [
        'run',
        (context ?? p.context).join(
          repoRoot,
          'packages',
          'xcross',
          'bin',
          'xcross.dart',
        ),
      ]);

  /// The xcross shipped next to the GUI in a release bundle
  /// (`<app folder>/xcross/bin/xcross[.exe]`), when present.
  static String? bundledNextTo(
    String guiExecutable, {
    required bool windows,
    bool Function(String path)? exists,
  }) {
    final context = windows ? p.windows : p.posix;
    final candidate = context.join(
      context.dirname(guiExecutable),
      'xcross',
      'bin',
      windows ? 'xcross.exe' : 'xcross',
    );
    return (exists ?? (_) => false)(candidate) ? candidate : null;
  }

  /// Whether [executable] is the CLI inside an XCross Studio bundle
  /// (`<app folder>/xcross/bin/xcross[.exe]` next to `xeasy_studio[.exe]`).
  /// Older versions saved that absolute path as the user's choice, which
  /// pinned every later copy of the app to one folder's CLI.
  static bool isStudioBundled(
    String executable, {
    required bool windows,
    required bool Function(String path) exists,
  }) {
    final context = windows ? p.windows : p.posix;
    final bin = context.dirname(executable);
    final cli = context.dirname(bin);
    if (context.basename(executable).toLowerCase() !=
            (windows ? 'xcross.exe' : 'xcross') ||
        context.basename(bin) != 'bin' ||
        context.basename(cli) != 'xcross') {
      return false;
    }
    return exists(
      context.join(
        context.dirname(cli),
        windows ? 'XEasy Studio.exe' : 'xeasy_studio',
      ),
    );
  }

  /// True for the default choice: the CLI bundled with the app, else
  /// `xcross` on PATH.
  bool get isDefault => executable == 'xcross' && prefixArguments.isEmpty;

  final String executable;
  final List<String> prefixArguments;

  List<String> argumentsFor(List<String> command) => [
    ...prefixArguments,
    ...command,
  ];

  Map<String, Object> toJson() => {
    'executable': executable,
    'prefixArguments': prefixArguments,
  };

  static XcrossInvocation fromJson(Object? json) {
    if (json
        case {
          'executable': final String executable,
          'prefixArguments': final List<Object?> prefix,
        }
        when executable.isNotEmpty) {
      return XcrossInvocation(executable, [for (final a in prefix) '$a']);
    }
    return const XcrossInvocation.binary();
  }

  @override
  String toString() => [executable, ...prefixArguments].join(' ');
}

/// Build mode of a Flutter app.
enum BuildMode { debug, profile, release }

/// `xcross logs --preset`.
enum LogPreset { push, crash, flutter }

/// Minimum log level for `xcross logs --level`.
enum LogLevel { debug, info, notice, error, fault }

/// The xcross command lines the GUI runs. The GUI holds no build or device
/// logic: every action is one of these commands.
abstract final class XcrossCommands {
  /// The host and project check. xcross has no top-level `doctor`;
  /// `flutter doctor` checks the toolchain, SDK, device service and sign-in
  /// (and the project when run inside one).
  static List<String> doctor() => const ['flutter', 'doctor'];

  static List<String> flutterDoctor() => const ['flutter', 'doctor'];

  static List<String> build({
    required BuildMode mode,
    bool ipa = true,
    String? buildName,
    String? buildNumber,
  }) => [
    'flutter',
    'build',
    '--${mode.name}',
    if (ipa) '--ipa',
    if (_set(buildName)) ...['--build-name', buildName!.trim()],
    if (_set(buildNumber)) ...['--build-number', buildNumber!.trim()],
  ];

  static List<String> run({required BuildMode mode, String? udid}) => [
    'flutter',
    'run',
    '--${mode.name}',
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> install(
    String path, {
    String? udid,
    String? ddi,
    bool launch = true,
  }) => [
    'install',
    path,
    if (_set(udid)) ...['--udid', udid!],
    if (_set(ddi)) ...['--ddi', ddi!],
    if (!launch) '--no-launch',
  ];

  /// `xcross sign` (feature 011): a signed .ipa next to the input, nothing
  /// installed. [udid] is registered and included in the profile.
  /// Feature 048: installs the touch helper (WebDriverAgent) on the iPhone,
  /// signed with the user's Apple account.
  static List<String> screenTouchSetup(String udid) => [
    'screen',
    'touch-setup',
    '--udid',
    udid,
    '--json',
  ];

  static List<String> sign(String path, {String? output, String? udid}) => [
    'sign',
    path,
    if (_set(output)) ...['-o', output!],
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> devices() => const ['devices', '--json'];

  /// `xcross screen stream` (feature 048): the live screen of [udid] on
  /// 127.0.0.1 until the job is cancelled.
  static List<String> screenStream(String udid) => [
    'screen',
    'stream',
    '--udid',
    udid,
    '--json',
  ];

  /// `xcross screen devices` (feature 048): iPhones on the Smooth mode driver,
  /// which Apple's device service (and so `devices`) cannot see.
  static List<String> screenDevices() => const ['screen', 'devices', '--json'];

  /// `xcross screen driver` (feature 048): Smooth mode on Windows. `enable`
  /// and `restore` change the iPhone's USB driver (Windows asks for admin).
  static List<String> screenDriver(String action, {String? udid}) => [
    'screen',
    'driver',
    action,
    if (_set(udid)) ...['--udid', udid!],
    '--json',
  ];

  // Feature 022: the release steps (features 018â€“021).

  /// `xcross release gate --json`.
  static List<String> releaseGate() => const ['release', 'gate', '--json'];

  /// The App Store build: signed, archived. With [autoBuildNumber] the build
  /// number saved in pubspec.yaml is kept unless App Store Connect already has
  /// it (or a higher one) for this version; then the next one it takes, so
  /// 2.0.0 (1) with build 1 uploaded becomes 2.0.0 (2). Other versions'
  /// builds do not count. Needs engine protocol 1.
  static List<String> appStoreBuild({bool autoBuildNumber = false}) => [
    'flutter',
    'build',
    '--release',
    '--ipa',
    '--export-method',
    'app-store',
    if (autoBuildNumber) ...['--build-number', 'keep'],
  ];

  /// `xcross icons check --json` (feature 023).
  static List<String> iconsCheck() => const ['icons', 'check', '--json'];

  /// `xcross icons preview --serve`: draws each design sent to it (feature
  /// 024), writing images into [folder].
  static List<String> iconsPreviewServe(String folder) => [
    'icons',
    'preview',
    '--serve',
    '--output',
    folder,
  ];

  /// `xcross icons generate` with a design's [options] and [flags]; [output]
  /// or [zip] leave the project alone (feature 024).
  static List<String> iconsDesign(
    String image,
    Map<String, String> options, {
    List<String> flags = const [],
    String? output,
    String? zip,
    bool save = false,
  }) => [
    'icons',
    'generate',
    image,
    for (final MapEntry(:key, :value) in options.entries) ...['--$key', value],
    for (final flag in flags) '--$flag',
    if (output != null) ...['--output', output],
    if (zip != null) ...['--zip', zip],
    if (save) '--save-config',
    '--json',
  ];

  /// `xcross splash check` as JSON (feature 024).
  static List<String> splashCheck() => const ['splash', 'check', '--json'];

  /// `xcross splash generate` with a design's [options] (feature 024).
  static List<String> splashGenerate(
    String logo,
    Map<String, String> options, {
    String? output,
    String? zip,
    bool save = false,
  }) => [
    'splash',
    'generate',
    logo,
    for (final MapEntry(:key, :value) in options.entries) ...['--$key', value],
    if (output != null) ...['--output', output],
    if (zip != null) ...['--zip', zip],
    if (save) '--save-config',
    '--json',
  ];

  /// `xcross icons generate` with the image, background (`auto` or
  /// `#RRGGBB`) and margin in percent, as JSON (feature 023).
  static List<String> iconsGenerate(
    String image, {
    String background = 'auto',
    int padding = 0,
  }) => [
    'icons',
    'generate',
    image,
    '--background',
    background,
    '--padding',
    '$padding',
    '--json',
  ];

  /// `xcross project version --json`, setting [version] and [build] or
  /// raising [bump] (`major`, `minor`, `patch`, `build`) when given.
  static List<String> projectVersion({
    String? version,
    String? build,
    String? bump,
  }) => [
    'project',
    'version',
    if (version != null) version.trim(),
    if (build != null) ...['--build', build.trim()],
    if (bump != null) ...['--bump', bump],
    '--json',
  ];

  /// `xcross release check --json`.
  static List<String> releaseCheck() => const [
    'release',
    'check',
    '--online',
    '--json',
  ];

  /// `xcross publish [<ipa>] --wait --json`; the app passes the IPA it
  /// checked, so the one uploaded is the one it looked at.
  static List<String> publish({String? ipa}) => [
    'publish',
    if (_set(ipa)) ipa!,
    '--wait',
    '--json',
  ];

  /// `xcross testflight status --json`.
  static List<String> testflightStatus() => const [
    'testflight',
    'status',
    '--json',
  ];

  /// `xcross testflight add --group <name>`.
  static List<String> testflightAdd(String group) => [
    'testflight',
    'add',
    '--group',
    group.trim(),
  ];

  /// `xcross testflight what-to-test "<text>"`.
  static List<String> whatToTest(String text) => [
    'testflight',
    'what-to-test',
    text.trim(),
  ];

  /// `xcross appstore status --json`.
  static List<String> appStoreStatus() => const [
    'appstore',
    'status',
    '--json',
  ];

  /// `xcross appstore submit [--dry-run]`.
  static List<String> appStoreSubmit({required bool dryRun}) => [
    'appstore',
    'submit',
    if (dryRun) '--dry-run',
  ];

  /// `xcross devices --watch --json` (feature 017): a snapshot at start and
  /// after every plug, unplug or device service change.
  static List<String> devicesWatch() => const ['devices', '--watch', '--json'];

  /// `xcross project bundle-id [original|prefixed] --json` (feature 016):
  /// read, or save, the App ID the open project is signed under.
  /// `xcross project inspect --json`: the iOS setup check (feature 051).
  static List<String> projectInspect() => const [
    'project',
    'inspect',
    '--json',
  ];

  /// `xcross project set-bundle-id <id> [--dry-run] --json`.
  static List<String> projectSetBundleId(
    String bundleId, {
    bool dryRun = false,
  }) => [
    'project',
    'set-bundle-id',
    bundleId.trim(),
    if (dryRun) '--dry-run',
    '--json',
  ];

  /// `xcross project firebase-import <plist> [--dry-run] --json`.
  static List<String> projectFirebaseImport(
    String plist, {
    bool dryRun = false,
  }) => [
    'project',
    'firebase-import',
    plist,
    if (dryRun) '--dry-run',
    '--json',
  ];

  /// `xcross appstore app --json`: the App Store Connect app record.
  static List<String> appStoreApp() => const ['appstore', 'app', '--json'];

  /// `xcross testflight status --version <v> --limit <n> --json`.
  static List<String> testflightBuildsOf(String version, {int limit = 25}) => [
    'testflight',
    'status',
    '--version',
    version,
    '--limit',
    '$limit',
    '--json',
  ];

  static List<String> projectBundleId({bool? realAppId}) => [
    'project',
    'bundle-id',
    if (realAppId != null) realAppId ? 'original' : 'prefixed',
    '--json',
  ];

  static List<String> appList({String? udid}) => [
    'app',
    'list',
    '--json',
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> appInfo(String bundleId, {String? udid}) => [
    'app',
    'info',
    bundleId,
    '--json',
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> logs({
    String? app,
    LogPreset? preset,
    List<String> processes = const [],
    String? grep,
    LogLevel? level,
    String? udid,
  }) => [
    'logs',
    '--json',
    if (_set(app)) ...['--app', app!.trim()],
    if (preset != null) ...['--preset', preset.name],
    for (final process in processes)
      if (_set(process)) ...['--process', process.trim()],
    if (_set(grep)) ...['--grep', grep!],
    if (level != null) ...['--level', level.name],
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> crashesList({String? app, String? udid}) => [
    'crashes',
    'list',
    '--json',
    if (_set(app)) ...['--app', app!.trim()],
    if (_set(udid)) ...['--udid', udid!],
  ];

  static List<String> crashesPull(
    String name, {
    required String outDirectory,
    String? udid,
  }) => [
    'crashes',
    'pull',
    name,
    '--out',
    outDirectory,
    if (_set(udid)) ...['--udid', udid!],
  ];
  // no Apple ID sign-in command (`auth --apple-id` stays in the CLI, unused).

  /// `xcross setup`: runs the setup script for the host's package manager
  /// (winget, Scoop, Chocolatey or direct downloads). [yes] accepts every
  /// installer without prompting (the GUI asks first).
  static List<String> setup({bool yes = false}) => ['setup', if (yes) '--yes'];

  /// `xcross setup --yes --manager direct` on Windows: with
  /// `XCROSS_SETUP_ONLY=<tool>` in the job's environment it installs one tool
  /// (see [setupOnlyTools]). Spec 037-B.
  static List<String> setupDirect() => const [
    'setup',
    '--yes',
    '--manager',
    'direct',
  ];

  /// The values `XCROSS_SETUP_ONLY` takes (setup/direct.ps1).
  static const setupOnlyTools = ['vs', 'swift', 'llvm', 'python'];

  /// `xcross sdk install <Xcode.xip>`: builds the Darwin SDK once.
  static List<String> sdkInstall(String xip) => ['sdk', 'install', xip];

  /// `xcross sdk clean`: deletes the installed Darwin SDK (spec 037-B).
  static List<String> sdkClean() => const ['sdk', 'clean'];

  static List<String> version() => const ['--version'];

  /// `xcross engine info --json`: which engine this is (see EngineIdentity).
  /// Engines without it are not the one the app needs.
  static List<String> engineInfo() => const ['engine', 'info', '--json'];

  // Feature 014: a Flutter SDK with an iOS compiler for this computer.
  static List<String> flutterSdkList() => const [
    'flutter',
    'sdk',
    'list',
    '--json',
  ];

  static List<String> flutterSdkAuto() => const [
    'flutter',
    'sdk',
    'auto',
    '--yes',
  ];

  /// `xcross flutter sdk install <version>` then [flutterSdkUse]: the pinned
  /// from the toolchain lock.
  static List<String> flutterSdkInstall(String version) {
    _exact(version);
    return ['flutter', 'sdk', 'install', version];
  }

  static List<String> flutterSdkUse(String version) {
    _exact(version);
    return ['flutter', 'sdk', 'use', version];
  }

  /// `xcross flutter sdk use <folder>`: iOS builds use the user's own Flutter
  /// SDK at [root] (the folder that has `bin/flutter`). Only an absolute
  /// path, so it can never be read as an option.
  static List<String> flutterSdkUseFolder(String root) {
    if (root.startsWith('-') ||
        !(p.windows.isAbsolute(root) || p.posix.isAbsolute(root))) {
      throw ArgumentError.value(root, 'root', 'an absolute folder');
    }
    return ['flutter', 'sdk', 'use', root];
  }

  static void _exact(String version) {
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
      throw ArgumentError.value(version, 'version', 'an exact x.y.z version');
    }
  }

  static List<String> flutterSdkReset() => const ['flutter', 'sdk', 'reset'];

  /// `xcross update --check`: reports the target version, installs nothing.
  static List<String> updateCheck() => const ['update', '--check'];

  /// `xcross ide vscode` / `xcross ide idea` (run in the project folder).
  static List<String> ide(String editor) => ['ide', editor];

  /// `xcross tunnel`: iOS 17+ developer tunnel (needs an Administrator
  /// terminal on Windows or sudo on Linux).
  static List<String> tunnel({bool wifi = false}) => [
    'tunnel',
    if (wifi) '--wifi',
  ];

  /// A team key passes [issuerId]; an individual key leaves it out
  /// (feature 015).
  static List<String> authApiKey({
    String? issuerId,
    required String keyId,
    required String privateKeyPath,
  }) => [
    'auth',
    if (_set(issuerId)) ...['--issuer-id', issuerId!.trim()],
    '--key-id',
    keyId.trim(),
    '--private-key',
    privateKeyPath,
  ];
  /// saved sign-in is not touched.
  static List<String> authAccount({
    String? issuerId,
    required String keyId,
    required String privateKeyPath,
  }) => [
    'auth',
    'account',
    '--json',
    if (_set(issuerId)) ...['--issuer-id', issuerId!.trim()],
    '--key-id',
    keyId.trim(),
    '--private-key',
    privateKeyPath,
  ];

  static List<String> authClean() => const ['auth', 'clean'];
  static List<String> authStatus() => const ['auth', 'status', '--json'];

  // Features 027 and 028: run in the project folder, so no --project.
  static List<String> permissionsList() => const [
    'permissions',
    'list',
    '--json',
  ];

  static List<String> permissionSet(String key, String sentence) => [
    'permissions',
    'set',
    key,
    sentence,
    '--json',
  ];

  static List<String> permissionRemove(String key) => [
    'permissions',
    'remove',
    key,
    '--json',
  ];

  static List<String> capabilitiesList() => const [
    'capabilities',
    'list',
    '--json',
  ];

  static List<String> capabilityAdd(
    String id, [
    List<String> values = const [],
  ]) => [
    'capabilities',
    'add',
    id,
    for (final value in values) ...['--value', value],
    '--json',
  ];

  static List<String> capabilityRemove(
    String id, [
    List<String> values = const [],
  ]) => [
    'capabilities',
    'remove',
    id,
    for (final value in values) ...['--value', value],
    '--json',
  ];

  static List<String> pluginStatus() => const ['plugin', 'status', '--json'];

  /// Offline by default. Online package advice is requested explicitly.
  static List<String> pluginReadiness({bool refresh = false}) => [
    'plugin',
    'readiness',
    '--json',
    if (refresh) '--refresh' else '--offline',
  ];

  static List<String> pluginUpgrade(
    String package,
    String version, {
    bool dryRun = false,
  }) => [
    'plugin',
    'upgrade',
    package,
    '--to',
    version,
    if (dryRun) '--dry-run',
    '--json',
  ];

  static List<String> pluginUpgradeUndo(String stamp) => [
    'plugin',
    'upgrade',
    '--undo',
    stamp,
    '--json',
  ];

  static List<String> pluginUpgradeApplyFixes(String stamp) => [
    'plugin',
    'upgrade',
    '--apply-fixes',
    stamp,
    '--json',
  ];

  /// Rewrites the draft of [plugin] after a backup (`plugin shim --force`).
  static List<String> pluginRegenerate(String plugin) => [
    'plugin',
    'shim',
    plugin,
    '--force',
  ];

  static List<String> pluginAck(String plugin) => [
    'plugin',
    'ack',
    plugin,
    '--json',
  ];

  static List<String> pluginList(String project) => [
    'plugin',
    'list',
    '--project',
    project,
  ];

  static List<String> pluginShim(
    String plugin, {
    required String project,
    bool force = false,
  }) => ['plugin', 'shim', plugin, '--project', project, if (force) '--force'];
  /// would leave out (runs `flutter pub get` unless [pub] is false).
  static List<String> iosPrepare({required String project, bool pub = true}) =>
      ['ios', 'prepare', '--json', '--project', project, if (!pub) '--no-pub'];

  /// [command] for display: secrets (`--password`) replaced by `â€¢â€¢â€¢â€¢`.
  static String display(List<String> command) {
    final shown = <String>[];
    for (var i = 0; i < command.length; i++) {
      final part = command[i];
      final sensitive = const {
        '--password',
        '--token',
        '--secret',
        '--api-key',
      };
      final equals = part.indexOf('=');
      if (equals > 0 && sensitive.contains(part.substring(0, equals))) {
        shown.add('${part.substring(0, equals)}=â€¢â€¢â€¢â€¢');
      } else {
        shown.add(part);
      }
      if (sensitive.contains(part) && i + 1 < command.length) {
        shown.add('â€¢â€¢â€¢â€¢');
        i++;
      }
    }
    return [
      'xcross',
      for (final part in shown) part.contains(' ') ? '"$part"' : part,
    ].join(' ');
  }

  static bool _set(String? value) => value != null && value.trim().isNotEmpty;
}
