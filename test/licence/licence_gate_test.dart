// account limits. The CLI itself is never gated.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/licence/account_limits.dart';
import 'package:xeasy_studio/src/licence/command_gate.dart';
import 'package:xeasy_studio/src/licence/entitlements.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';
import '../ui/app_test.dart' show settle, go;

const _proKey = 'PRO-CCCC-DDDD-5678';

({StudioServices services, FakeLauncher launcher, LicenceController licence})
_services({Completer<void>? holdBuild}) {
  final launcher = FakeLauncher(
    onStart: (process, arguments) async {
      if (arguments.contains('build') && holdBuild != null) {
        await holdBuild.future;
      }
      await process.exit(0);
    },
  );
  final provider = FakeLicenceProvider(
    keys: {
      _proKey: LicenceResult(
        status: LicenceStatus.activeNotRenewing,
        plan: 'pro',
        endsAt: DateTime.utc(2099),
        paidMonths: 1,
      ),
    },
  );
  final licence = LicenceController(
    config: LicenceConfig.parse(url: 'https://licence.example'),
    keyStore: MemoryKeyStore(),
    provider: provider,
  );
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => const XcrossInvocation.binary(),
  );
  final services = StudioServices(
    host: HostPlatform.current(),
    launcher: launcher,
    settings: Settings()..skipRequirementsAtLaunch = true,
    jobs: jobs,
    logs: LogSession(jobs, notifyEvery: Duration.zero),
    licence: licence,
  );
  return (services: services, launcher: launcher, licence: licence);
}

void main() {
  group('Command check', () {
    test('free commands are never gated, Pro ones name their feature', () {
      final free = [
        XcrossCommands.doctor(),
        XcrossCommands.install('app.ipa'),
        XcrossCommands.devices(),
        XcrossCommands.devicesWatch(),
        XcrossCommands.appList(),
        XcrossCommands.appInfo('com.example'),
        XcrossCommands.logs(),
        XcrossCommands.crashesList(),
        XcrossCommands.setup(yes: true),
        XcrossCommands.version(),
        XcrossCommands.updateCheck(),
        XcrossCommands.authStatus(),
        XcrossCommands.authClean(),
        XcrossCommands.iconsCheck(),
        XcrossCommands.splashCheck(),
        XcrossCommands.releaseGate(),
        XcrossCommands.releaseCheck(),
        XcrossCommands.testflightStatus(),
        XcrossCommands.appStoreStatus(),
        XcrossCommands.permissionsList(),
        XcrossCommands.capabilitiesList(),
        XcrossCommands.pluginStatus(),
        XcrossCommands.pluginReadiness(refresh: true),
        XcrossCommands.pluginUpgrade('camera', '2.0.0'),
        XcrossCommands.pluginUpgradeUndo('20261129-123000'),
        XcrossCommands.pluginUpgradeApplyFixes('20261129-123000'),
        XcrossCommands.flutterSdkList(),
        // The toolchain setup is Free (owner 2026-11-12).
        XcrossCommands.sdkInstall('Xcode.xip'),
        XcrossCommands.flutterSdkAuto(),
        XcrossCommands.flutterSdkReset(),
        XcrossCommands.projectBundleId(),
        XcrossCommands.projectVersion(),
      ];
      for (final command in free) {
        expect(proFeatureOfCommand(command), isNull, reason: '$command');
      }
      final pro = {
        XcrossCommands.build(mode: BuildMode.release): ProFeature.buildRun,
        XcrossCommands.run(mode: BuildMode.debug): ProFeature.buildRun,
        XcrossCommands.appStoreBuild(): ProFeature.buildRun,
        XcrossCommands.publish(): ProFeature.release,
        XcrossCommands.testflightAdd('Testers'): ProFeature.release,
        XcrossCommands.appStoreSubmit(dryRun: false): ProFeature.release,
        XcrossCommands.projectVersion(bump: 'build'): ProFeature.release,
        XcrossCommands.projectBundleId(realAppId: true): ProFeature.signing,
        XcrossCommands.ide('vscode'): ProFeature.ideIntegration,
        XcrossCommands.permissionSet('NSCameraUsageDescription', 'x'):
            ProFeature.projectEditor,
        XcrossCommands.pluginRegenerate('camera'): ProFeature.projectEditor,
        XcrossCommands.iosPrepare(project: 'p'): ProFeature.iosPrepare,
      };
      pro.forEach((command, feature) {
        expect(proFeatureOfCommand(command), feature, reason: '$command');
      });
    });

    test('AC-034-2 on Free a Pro command fails at once and says why', () async {
      final rig = _services();
      final job = rig.services.jobs.run(
        'Build',
        XcrossCommands.build(mode: BuildMode.release),
      );
      expect(await job.done, JobStatus.failed);
      expect(rig.launcher.starts, isEmpty);
      expect(
        job.lines.map((l) => l.text).join('\n'),
        contains('Start the 14-day trial'),
      );
      // A free command still runs.
      final devices = rig.services.jobs.run(
        'Devices',
        XcrossCommands.devices(),
      );
      expect(await devices.done, JobStatus.succeeded);
      expect(rig.launcher.starts, hasLength(1));
    });

    test('AC-034-5 the CLI gets no licence argument or variable', () async {
      final rig = _services();
      await rig.licence.activate(_proKey);
      final job = rig.services.jobs.run(
        'Build',
        XcrossCommands.build(mode: BuildMode.release),
        structured: true,
      );
      expect(await job.done, JobStatus.succeeded);
      final start = rig.launcher.starts.single;
      final seen = [
        ...start.arguments,
        ...start.environment.keys,
        ...start.environment.values,
      ].join(' ');
      expect(seen, isNot(contains(_proKey)));
      expect(seen.toLowerCase(), isNot(contains('licen')));
    });

    test('AC-034-23 a running Pro job finishes when the plan drops', () async {
      final hold = Completer<void>();
      final rig = _services(holdBuild: hold);
      await rig.licence.activate(_proKey);
      final job = rig.services.jobs.run(
        'Build',
        XcrossCommands.build(mode: BuildMode.release),
      );
      await Future<void>.delayed(Duration.zero);
      await rig.licence.deactivate();
      expect(job.isRunning, isTrue);
      hold.complete();
      expect(await job.done, JobStatus.succeeded);
      // The next Pro action is the one that waits for a plan.
      final next = rig.services.jobs.run(
        'Build',
        XcrossCommands.build(mode: BuildMode.release),
      );
      expect(await next.done, JobStatus.failed);
    });
  });

  group('Account limits (US6)', () {
    final accounts = ['in-use', 'recent', 'older', 'oldest'];
    final used = {
      'in-use': DateTime.utc(2026, 1, 1),
      'recent': DateTime.utc(2026, 11, 1),
      'older': DateTime.utc(2026, 6, 1),
      'oldest': DateTime.utc(2025, 1, 1),
    };
    Set<String> allowed(int? limit) => switchableAccounts(
      accounts,
      limit: limit,
      inUse: (a) => a == 'in-use',
      lastUsed: (a) => used[a],
    );

    test('AC-034-34 the account in use, then the most recent, fill it', () {
      expect(allowed(1), {'in-use'});
      expect(allowed(2), {'in-use', 'recent'});
      expect(allowed(null), accounts.toSet());
    });

    test('AC-034-35 accounts over the limit stay, with a reason', () {
      expect(accounts, hasLength(4), reason: 'nothing is removed');
      expect(accountLimitReason(1), contains('Pro allows 2'));
      expect(accountLimitReason(2), contains('Team allow any number'));
    });
  });

  group('Pro pages', () {
    Future<void> pump(WidgetTester tester, StudioServices services) async {
      await tester.binding.setSurfaceSize(const Size(1600, 4000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        StudioApp(startupChecks: false, services: services),
      );
      await settle(tester);
    }

    testWidgets('AC-034-2 Free: Pro pages open and offer the trial', (
      tester,
    ) async {
      final rig = _services();
      await pump(tester, rig.services);
      for (final (page, title) in [
        ('Build & Run', 'Build & Run needs Pro'),
        ('Release', 'Release needs Pro'),
        ('Archives', 'Archives needs Pro'),
        ('App icon', 'App icon needs Pro'),
        ('Project', 'The project editor needs Pro'),
      ]) {
        await go(tester, page);
        await settle(tester);
        expect(find.text(title), findsOneWidget, reason: page);
        expect(find.text('Start the 14-day trial'), findsWidgets);
        expect(find.text('Enter a licence key'), findsWidgets);
      }
    });

    testWidgets('A paid plan shows no Pro banner', (tester) async {
      final rig = _services();
      await rig.licence.activate(_proKey);
      await pump(tester, rig.services);
      await go(tester, 'Build & Run');
      await settle(tester);
      expect(find.text('Build & Run needs Pro'), findsNothing);
    });

    testWidgets('"Enter a licence key" opens the Licence card', (tester) async {
      final rig = _services();
      await pump(tester, rig.services);
      await go(tester, 'Release');
      await settle(tester);
      await tester.tap(find.text('Enter a licence key').first);
      await settle(tester);
      expect(find.text('Licence key'), findsOneWidget);
    });
  });
}
