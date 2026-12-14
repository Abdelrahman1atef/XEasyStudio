import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'app/app.dart';
import 'app/services.dart';
import 'design_system/theme/x_theme.dart';
import 'features/devices/device_screen_panel.dart';
import 'src/device_screen/screen_window_host.dart';
import 'src/state/device_screen.dart';
import 'src/state/devices.dart';
import 'src/analytics/app_events.dart';
import 'src/cli/process_launcher.dart';
import 'src/cli/xcross_commands.dart';
import 'src/engine/engine_installer.dart';
import 'src/product.dart';
import 'src/toolchain/toolchain_lock.dart';
import 'src/host/host_platform.dart';
import 'src/licence/account_api.dart';
import 'src/licence/account_controller.dart';
import 'src/licence/campaign_status.dart';
import 'src/licence/key_store.dart';
import 'src/licence/licence_config.dart';
import 'src/licence/licence_controller.dart';
import 'src/licence/licence_provider.dart';
import 'src/licence/machine_identity.dart';
import 'src/licence/supabase_licence_provider.dart';
import 'src/licence/trial_quota.dart';
import 'src/reports/error_report.dart';
import 'src/reports/error_reporter.dart';
import 'src/setup/installer_runner.dart';
import 'src/setup/setup_controller.dart';
import 'src/setup/studio_updater.dart';
import 'src/setup/tool_probe.dart';
import 'src/setup/xip_finder.dart';
import 'src/tickets/ticket_sender.dart';
import 'src/usage/usage_tracker.dart';
import 'src/state/job.dart';
import 'src/state/settings.dart';
import 'src/state/signing_accounts.dart';
import 'src/workbench/ide_services.dart';
import 'src/workbench/ide_settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await ToolchainLock.load(); // the one lock of tool versions (spec 038)
  final host = HostPlatform.current();
  // The settings folder had another name before the product was renamed.
  host.migrateConfigDirectory(Platform.environment);
  final settings = await Settings.load(
    host.configDirectory(Platform.environment),
  );
  // A release bundle ships xcross next to the GUI; the default choice uses
  // it, resolved for each job and never saved as a path.
  bool exists(String path) => File(path).existsSync();
  settings.bundledXcross = XcrossInvocation.bundledNextTo(
    Platform.resolvedExecutable,
    windows: Platform.isWindows,
    exists: exists,
  );
  settings.managedXcross = EngineInstaller(
    fetcher: IoReleaseFetcher(),
    launcher: IoProcessLauncher(host),
    configDirectory: host.configDirectory(Platform.environment),
  ).executable;
  // Older versions saved the bundled CLI's absolute path as the choice.
  if (XcrossInvocation.isStudioBundled(
    settings.invocation.executable,
    windows: Platform.isWindows,
    exists: exists,
  )) {
    settings.invocation = const XcrossInvocation.binary();
  }
  // script saved, so the accounts used before are already listed.
  final appData = Platform.environment['APPDATA'];
  final signingAccounts = await SigningAccounts.load(
    host.configDirectory(Platform.environment),
    importFrom: appData == null
        ? null
        : File(
            '$appData${Platform.pathSeparator}xcross'
            '${Platform.pathSeparator}key-profiles.json',
          ),
  );
  final launcher = IoProcessLauncher(host);
  // Feature 048: the pop-out window (`--device-screen --udid <udid>`): only
  // the iPhone screen, none of the app's other startup work.
  if (args.contains(deviceScreenSwitch)) {
    final at = args.indexOf('--udid');
    if (at >= 0 && at + 1 < args.length) {
      settings.udid = args[at + 1]; // this window only; not saved
    }
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => settings.effectiveInvocation,
    );
    runApp(
      DeviceScreenWindowApp(
        controller: DeviceScreenController(
          jobs,
          DeviceController(jobs, settings),
          settings,
        ),
        theme: xLightTheme(),
        darkTheme: xDarkTheme(),
        themeMode: switch (settings.theme) {
          ThemePreference.dark => ThemeMode.dark,
          ThemePreference.light => ThemeMode.light,
          ThemePreference.system => ThemeMode.system,
        },
      ),
    );
    return;
  }
  // cached state shows at once and the first check runs in the background.
  final configDirectory = host.configDirectory(Platform.environment);
  final licenceConfig = LicenceConfig.fromEnvironment();
  final LicenceKeyStore keyStore = Platform.isWindows
      ? WindowsDpapiKeyStore(
          File('$configDirectory${Platform.pathSeparator}licence.key'),
        )
      : Platform.isLinux
      ? SecretToolKeyStore(service: 'studio-licence')
      : MemoryKeyStore();
  AccountController? account;
  if (licenceConfig.accountConfigured) {
    account = AccountController(
      api: SupabaseAccountApi(
        baseUrl: licenceConfig.supabaseUrl!,
        publishableKey: licenceConfig.supabaseKey!,
      ),
      store: Platform.isWindows
          ? WindowsDpapiKeyStore(
              File('$configDirectory${Platform.pathSeparator}session.key'),
            )
          : Platform.isLinux
          ? SecretToolKeyStore(
              service: 'studio-licence',
              account: 'session',
              label: '$productName sign-in',
            )
          : MemoryKeyStore(),
    );
    await account.load();
  }
  final licence = LicenceController(
    config: licenceConfig,
    keyStore: keyStore,
    account: account,
    provider: licenceConfig.accountConfigured
        ? SupabaseLicenceProvider(
            baseUrl: licenceConfig.supabaseUrl!,
            publishableKey: licenceConfig.supabaseKey!,
            pc: pcInfo,
          )
        : licenceConfig.serviceUrl == null
        ? null
        : LocalLicenceProvider(licenceConfig.serviceUrl!),
    cacheFile: File('$configDirectory${Platform.pathSeparator}licence.json'),
  );
  // off when the user turns it off, and none without a service to send to.
  const eventsVersion = String.fromEnvironment('APP_VERSION');
  final signedInAccount = account;
  final events = licenceConfig.accountConfigured
      ? AppEvents(
          baseUrl: licenceConfig.supabaseUrl!,
          publishableKey: licenceConfig.supabaseKey!,
          accessToken: () async =>
              signedInAccount != null && signedInAccount.signedIn
              ? signedInAccount.accessToken()
              : null,
          enabled: () => settings.shareUsageStats,
          appVersion: eventsVersion.isNotEmpty
              ? eventsVersion
              : const String.fromEnvironment('BUILD_DATE'),
          os: Platform.operatingSystem,
        )
      : null;
  // answer exists before sign-in). Fails closed: no answer, no line.
  final publicCampaign = licenceConfig.accountConfigured
      ? PublicCampaignController(
          baseUrl: licenceConfig.supabaseUrl!,
          publishableKey: licenceConfig.supabaseKey!,
        )
      : null;
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => settings.effectiveInvocation,
  );
  // Error reports (owner 2026-11-11): app errors and failed builds are offered
  // to the user ("Send a report?"); nothing is sent without their yes or their
  // "Always send". Off in builds without the service (developer builds).
  final signedIn = account;
  final reports = ErrorReporter(
    settings: settings,
    sender: licenceConfig.accountConfigured
        ? ReportSender(
            baseUrl: licenceConfig.supabaseUrl!,
            publishableKey: licenceConfig.supabaseKey!,
            accessToken: signedIn == null
                ? null
                : () async => signedIn.signedIn ? signedIn.accessToken() : null,
          )
        : null,
    scrubber: ReportScrubber.forThisPc(),
    appVersion: const String.fromEnvironment('BUILD_DATE'),
    os: () {
      final os =
          '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
      return os.length > 80 ? os.substring(0, 80) : os;
    }(),
    outbox: File(
      '$configDirectory${Platform.pathSeparator}reports-outbox.json',
    ),
  );
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (details.silent) return;
    events?.error('unexpected');
    reports.reportError(
      details.exception,
      details.stack,
      source: 'flutter',
      context: details.context?.toDescription(),
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    events?.error('unexpected');
    reports.reportError(error, stack, source: 'platform');
    return true;
  };
  // spec 044: the IDE workbench (its own settings file and secret store).
  final ide = IdeServices(
    settings: await IdeSettings.load(configDirectory),
    configDirectory: configDirectory,
    secretStore: Platform.isWindows
        ? WindowsDpapiKeyStore(
            File('$configDirectory${Platform.pathSeparator}ide-secrets.key'),
          )
        : MemoryKeyStore(),
    xcrossExecutable: () => settings.effectiveInvocation.executable,
  );
  await ide.environment.load();
  // spec 045: Studio finds and installs the host tools itself on Windows.
  final arm64 = Abi.current() == Abi.windowsArm64;
  final installerRunner = Platform.isWindows ? WindowsInstallerRunner() : null;
  final downloads = p.join(configDirectory, 'downloads');
  // No engine at all (nothing on PATH, nothing installed): the setup page
  // opens with it ticked, and nothing that needs it runs at start-up.
  Future<bool> engineAvailable() async {
    final invocation = settings.effectiveInvocation;
    if (!invocation.isDefault || !Platform.isWindows) return true;
    final env = {
      ...Platform.environment,
      ...await host.currentEnvironment(Platform.environment),
    };
    try {
      IoProcessLauncher.resolveWindowsExecutable(invocation.executable, env);
      return true;
    } on Object {
      return false;
    }
  }

  const appVersion = String.fromEnvironment('APP_VERSION');
  final studioUpdater = appVersion.isEmpty || !licenceConfig.accountConfigured
      ? null
      : StudioUpdater(
          api: SupabaseReleaseApi(
            baseUrl: licenceConfig.supabaseUrl!,
            publishableKey: licenceConfig.supabaseKey!,
            platform: Platform.isLinux ? 'linux' : 'windows',
          ),
          currentVersion: appVersion,
          workDirectory: downloads,
          startInstaller: host.startOutsideApp,
          // Linux ships a portable archive, not an installer.
          openDownloadPage: Platform.isLinux
              ? () => launcher.openUrl(
                  '${documentationBaseUrl.replaceFirst(RegExp(r'/+$'), '')}'
                  '/download/',
                )
              : null,
          quit: () async {
            await ide.runExitHooks();
            await jobs.stopAll();
            exit(0);
          },
        );
  runApp(
    StudioApp(
      splash: true,
      services: StudioServices(
        // Feature 048: iPhones in Smooth mode are not listed by Apple's
        // device service; look for them every few seconds (Windows only).
        screenPoll: Platform.isWindows ? const Duration(seconds: 5) : null,
        screenWindows: ProcessScreenWindowHost(),
        engineAvailable: engineAvailable,
        studioUpdater: studioUpdater,
        setup: (requirements) => SetupController(
          requirements: requirements,
          jobs: jobs,
          workDirectory: downloads,
          probe: Platform.isWindows
              ? WindowsToolProbe(host: host, arm64: arm64)
              : null,
          runner: installerRunner,
          reports: reports,
          arm64: arm64,
          browserDownloads: downloadsFolder,
        ),
        ide: ide,
        host: host,
        launcher: launcher,
        settings: settings,
        jobs: jobs,
        signingAccounts: signingAccounts,
        licence: licence,
        account: account,
        trialQuota:
            !const bool.fromEnvironment('TRIAL_QUOTA_ENABLED') ||
                account == null ||
                !licenceConfig.accountConfigured
            ? null
            : TrialQuota(
                baseUrl: licenceConfig.supabaseUrl!,
                publishableKey: licenceConfig.supabaseKey!,
                account: account,
                licence: licence,
              ),
        reports: reports,
        // spec 047: "Send feedback" tickets, with the session's email.
        tickets: licenceConfig.accountConfigured
            ? TicketSender(
                baseUrl: licenceConfig.supabaseUrl!,
                publishableKey: licenceConfig.supabaseKey!,
                accessToken: signedIn == null
                    ? null
                    : () async =>
                          signedIn.signedIn ? signedIn.accessToken() : null,
                appVersion: const String.fromEnvironment('BUILD_DATE'),
                os: reports.os,
              )
            : null,
        events: events,
        publicCampaign: publicCampaign,
        usage: account == null || !licenceConfig.accountConfigured
            ? null
            : UsageTracker(
                baseUrl: licenceConfig.supabaseUrl!,
                publishableKey: licenceConfig.supabaseKey!,
                accessToken: () async =>
                    account!.signedIn ? account.accessToken() : null,
                hasSigningAccount: () => signingAccounts.accounts.isNotEmpty,
              ),
      ),
    ),
  );
  events?.launch();
  if (publicCampaign != null) unawaited(publicCampaign.load());
  // Reports agreed to while offline go once the app has settled.
  unawaited(
    Future<void>.delayed(const Duration(seconds: 20), reports.flushOutbox),
  );
  if (account != null) {
    // Signing in checks the licence at once; signing out forgets the account's.
    var wasSignedIn = account.signedIn;
    account.addListener(() {
      final now = account!.signedIn;
      if (now == wasSignedIn) return;
      wasSignedIn = now;
      unawaited(now ? licence.checkNow() : licence.accountSignedOut());
    });
  }
  unawaited(licence.start());
}
