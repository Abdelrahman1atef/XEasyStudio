import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../src/cli/process_launcher.dart';
import '../src/cli/cli_capabilities.dart';
import '../src/cli/xcross_commands.dart';
import '../src/cli/xcross_events.dart';
import '../src/engine/engine_identity.dart';
import '../src/engine/engine_installer.dart';
import '../src/host/host_platform.dart';
import '../src/licence/command_gate.dart';
import '../src/licence/trial_quota.dart';
import '../src/licence/key_store.dart';
import '../src/licence/licence_config.dart';
import '../src/licence/account_controller.dart';
import '../src/licence/licence_controller.dart';
import '../src/product.dart';
import '../src/reports/error_reporter.dart';
import '../src/setup/setup_controller.dart';
import '../src/setup/setup_coordinator.dart';
import '../src/setup/studio_updater.dart';
import '../src/state/device_screen.dart';
import '../src/state/devices.dart';
import '../src/state/job.dart';
import '../src/state/log_session.dart';
import '../src/state/project_health.dart';
import '../src/state/readiness.dart';
import '../src/state/requirements.dart';
import '../src/state/settings.dart';
import '../src/state/signing_accounts.dart';
import '../src/tickets/ticket_sender.dart';
import '../src/analytics/app_events.dart';
import '../src/licence/campaign_status.dart';
import '../src/usage/usage_tracker.dart';
import '../src/workbench/ide_services.dart';
import 'app_controller.dart';

/// The app's long-lived objects, created once.
class StudioServices {
  /// Sign-in (spec 037); null in builds and tests without it.
  final AccountController? account;
  final TrialQuota? trialQuota;
  final AppEvents? events;
  final PublicCampaignController? publicCampaign;

  StudioServices({
    required this.host,
    required this.launcher,
    required this.settings,
    required this.jobs,
    LogSession? logs,
    ReadinessController? readiness,
    DeviceController? devices,
    this._deviceScreen,
    AppController? app,
    ProjectHealthController? projectHealth,
    CliCapabilities? capabilities,
    SigningAccounts? signingAccounts,
    LicenceController? licence,
    this.account,
    EngineInstaller? engineInstaller,
    RequirementsController? requirements,
    ErrorReporter? reports,
    UsageTracker? usage,
    this.events,
    this.publicCampaign,
    this.trialQuota,
    IdeServices? ide,
    SetupController Function(RequirementsController requirements)? setup,
    Future<bool> Function()? engineAvailable,
    this.studioUpdater,
    this.tickets,
    this.screenPoll,
    this.screenWindows,
  }) : logs = logs ?? LogSession(jobs),
       // spec 044: the IDE workbench (classic layout in tests by default).
       ide = ide ?? IdeServices(),
       // Error reports: off without a reporter (tests, developer builds).
       reports = reports ?? ErrorReporter(settings: settings),
       readiness = readiness ?? ReadinessController(jobs, settings),
       devices = devices ?? DeviceController(jobs, settings),
       app = app ?? AppController(),
       projectHealth = projectHealth ?? ProjectHealthController(jobs, settings),
       signingAccounts = signingAccounts ?? SigningAccounts(),
       // everything unlocked, no licence traffic.
       licence =
           licence ??
           LicenceController(
             config: const LicenceConfig(off: true),
             keyStore: MemoryKeyStore(),
           ),
       capabilities =
           capabilities ??
           CliCapabilities(
             launcher: launcher,
             invocation: settings.effectiveInvocation,
           ),
       engineInstaller =
           engineInstaller ??
           EngineInstaller(
             fetcher: IoReleaseFetcher(),
             launcher: launcher,
             configDirectory: host.configDirectory(Platform.environment),
             releases: EngineReleases.fromEnvironment(),
           ) {
    this.requirements =
        requirements ??
        RequirementsController(
          readiness: this.readiness,
          devices: this.devices,
          settings: settings,
          jobs: jobs,
          engine: this.engineInstaller,
        );
    // spec 045: the one-click setup and what starts at launch.
    this.setup =
        setup?.call(this.requirements) ??
        SetupController(
          requirements: this.requirements,
          jobs: jobs,
          workDirectory: p.join(
            host.configDirectory(Platform.environment),
            'downloads',
          ),
          reports: this.reports,
        );
    setupCoordinator = SetupCoordinator(
      settings: settings,
      readiness: this.readiness,
      devices: this.devices,
      requirements: this.requirements,
      setup: this.setup,
      projectHealth: this.projectHealth,
      engineAvailable: engineAvailable,
    );
    settings.addListener(_invocationChanged);
    this.readiness.addListener(_rememberSignedIn);
    // A failed build or setup is offered as an error report.
    jobs.onStarted = (job) {
      usage?.jobStarted(job);
      events?.jobStarted(job, this.licence.effective);
    };
    jobs.authorize = trialQuota?.authorize;
    jobs.onFinished = (job) {
      this.reports.jobFinished(job);
      usage?.jobFinished(job);
      events?.jobFinished(job);
      if (trialQuota != null) unawaited(trialQuota!.finished(job));
    };
    if (usage != null && account != null) {
      var signedIn = account!.signedIn;
      var hasSigning = this.signingAccounts.accounts.isNotEmpty;
      if (signedIn) usage.record('login', 'succeeded');
      account!.addListener(() {
        final current = account!.signedIn;
        if (current && !signedIn) usage.record('login', 'succeeded');
        signedIn = current;
      });
      this.signingAccounts.addListener(() {
        final current = this.signingAccounts.accounts.isNotEmpty;
        if (current != hasSigning && account!.signedIn) {
          usage.record('signing_account', 'state');
        }
        hasSigning = current;
      });
    }
    _watchEvents();
    this.reports
      ..engineVersion ??= (() => this.readiness.cliVersion)
      ..projectPath ??= (() => settings.projectPath);
    // it. The CLI is never gated and never sees licence data.
    jobs.refuse = (command) {
      // An engine the app may not use (the original xcross, an old build)
      // makes App Store builds without the icon: no builds, no uploads.
      if (this.readiness.engineProblem case final problem?
          when EngineIdentity.needsSupportedEngine(command)) {
        return problem;
      }
      // A newer engine with build fixes is released: update it first.
      if (this.requirements.engineUpdateReason case final reason?
          when EngineIdentity.needsSupportedEngine(command)) {
        return reason;
      }
      final feature = proFeatureOfCommand(command);
      if (feature == null || this.licence.allows(feature)) return null;
      final how = this.licence.config.accountConfigured
          ? 'Buy a pass or enter a licence key in Settings.'
          : 'Start the 14-day trial or enter a licence key in Settings.';
      return 'This needs $productName Pro. $how Running the same command in a '
          'terminal is not affected.';
    };
  }
  void _watchEvents() {
    final events = this.events;
    if (events == null) return;
    final account = this.account;
    if (account != null) {
      var signedIn = account.signedIn;
      var message = account.message;
      account.addListener(() {
        final now = account.signedIn;
        if (now && !signedIn) events.authSuccess();
        final current = account.message;
        if (current != null && current.error && !identical(current, message)) {
          events.authFail();
        }
        signedIn = now;
        message = current;
      });
    }
    var destination = app.destination;
    app.addListener(() {
      if (app.destination == destination) return;
      destination = app.destination;
      events.featureUse(destination.name);
    });
  }
  /// saved here or with the CLI.
  void _rememberSignedIn() {
    final key = readiness.savedSignIn?.apiKey;
    if (key != null && readiness.signing.health == Health.ok) {
      signingAccounts.remember(key);
    }
  }
  /// The saved sign-in is not touched. A refusal is kept as a note on the row.
  Future<void> lookupAccountDetails(SigningAccount account) async {
    if (signingAccounts.isLooking(account)) return;
    signingAccounts.lookupStarted(account);
    AccountDetailsReport? report;
    final job = jobs.background(
      'Account details',
      XcrossCommands.authAccount(
        issuerId: account.issuerId,
        keyId: account.keyId,
        privateKeyPath: account.privateKeyPath,
      ),
      onEvent: (event) {
        if (event is AccountDetailsReport) report = event;
      },
    );
    await job.done;
    signingAccounts.lookupFinished(
      account,
      holderName: report?.holderName,
      teamId: report?.teamId,
      problem: report == null
          ? 'Apple could not be asked with this key.'
          : report!.problem,
    );
  }

  /// Looks up each saved account that has no holder yet and has not been
  /// asked about since Studio started.
  void lookupMissingAccountDetails() {
    for (final account in signingAccounts.accounts) {
      if (account.holderName == null &&
          !signingAccounts.attempted(account) &&
          account.fileExists) {
        unawaited(lookupAccountDetails(account));
      }
    }
  }

  void _invocationChanged() =>
      capabilities.updateInvocation(settings.effectiveInvocation);

  final HostPlatform host;
  final ProcessLauncher launcher;
  final Settings settings;
  final JobCenter jobs;
  final LogSession logs;
  final ReadinessController readiness;
  final DeviceController devices;

  /// Feature 048: the live iPhone screen (Device screen panel).
  late final DeviceScreenController deviceScreen =
      _deviceScreen ??
      DeviceScreenController(
        jobs,
        devices,
        settings,
        smoothPoll: screenPoll,
        windows: screenWindows,
      );
  final DeviceScreenController? _deviceScreen;

  /// Feature 048: how often to look for iPhones in Smooth mode (the app on
  /// Windows); null in tests.
  final Duration? screenPoll;

  /// Feature 048: opens the Device screen in its own window (the app); null
  /// in tests.
  final ScreenWindowHost? screenWindows;
  final AppController app;

  /// What the open project needs (features 027 and 028).
  final ProjectHealthController projectHealth;
  final CliCapabilities capabilities;
  final EngineInstaller? engineInstaller;
  late final RequirementsController requirements;

  /// spec 045: the tools list with one Install button.
  late final SetupController setup;

  /// spec 045: start-up checks, the setup page and engine update checks, the
  /// same for both window layouts.
  late final SetupCoordinator setupCoordinator;

  /// spec 045: "Update XEasy Studio"; null in builds without a version or a
  /// release service (developer builds, tests).
  final StudioUpdater? studioUpdater;

  /// spec 047: "Send feedback" tickets; null in builds without the service
  /// (developer builds, tests), which hides the button.
  final TicketSender? tickets;

  /// The API-key accounts used before (feature 030).
  final SigningAccounts signingAccounts;

  /// The licence: plan, key and checks (spec 034).
  final LicenceController licence;

  /// App errors and failed builds, asked about and sent (owner 2026-11-11).
  final ErrorReporter reports;

  /// spec 044: the IDE workbench's services.
  final IdeServices ide;
}

/// Hands [StudioServices] down the widget tree.
class Services extends InheritedWidget {
  const Services({super.key, required this.services, required super.child});

  final StudioServices services;

  static StudioServices of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Services>()!.services;

  @override
  bool updateShouldNotify(Services oldWidget) => oldWidget.services != services;
}
