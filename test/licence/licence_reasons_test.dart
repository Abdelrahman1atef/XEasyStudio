import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/toolchain/toolchain_lock.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';
import '../ui/app_test.dart' show settle, go, check;

const _proKey = 'PRO-CCCC-DDDD-5678';
const _needsPro =
    'Needs Pro. Start the 14-day trial or enter a licence key in Settings.';

late FakeLauncher _launcher;

Future<LicenceController> _pump(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1500, 3600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final launcher = _launcher = FakeLauncher(
    onStart: (process, arguments) async {
      final command = arguments.join(' ');
      if (command == '--version') process.out('xcross 9.9.9-test');
      if (command == 'engine info --json') {
        process.out(
          '{"v":1,"type":"engine_info","engine":"xcross-studio",'
          '"protocol":1,"version":"9.9.9-test"}',
        );
      }
      if (command == XcrossCommands.doctor().join(' ')) {
        // Flutter has no iOS compiler and the Xcode SDK is missing.
        process
          ..out(
            check(
              'Flutter project',
              'Flutter SDK',
              'failure',
              'No suitable Flutter.',
            ),
          )
          ..out(
            check(
              'iOS toolchain',
              'Darwin SDK',
              'failure',
              'Missing or incomplete.',
            ),
          );
      }
      await process.exit(0);
    },
  );
  final licence = LicenceController(
    config: LicenceConfig.parse(url: 'https://licence.example'),
    keyStore: MemoryKeyStore(),
    provider: FakeLicenceProvider(
      keys: {
        _proKey: LicenceResult(
          status: LicenceStatus.activeNotRenewing,
          plan: 'pro',
          endsAt: DateTime.utc(2099),
          paidMonths: 1,
        ),
      },
    ),
  );
  await licence.load();
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => const XcrossInvocation.binary(),
  );
  await tester.pumpWidget(
    StudioApp(
      services: StudioServices(
        host: HostPlatform.current(),
        launcher: launcher,
        settings: Settings()..xcodeXip = r'C:\dl\Xcode.xip',
        jobs: jobs,
        logs: LogSession(jobs, notifyEvery: Duration.zero),
        licence: licence,
      ),
    ),
  );
  await settle(tester);
  // The requirements window opens at launch while anything required is missing.
  if (find.text('Close').evaluate().isNotEmpty) {
    await tester.tap(find.text('Close'));
    await settle(tester, 14);
  }
  return licence;
}

/// The Xcode SDK's Install and the tools list's Install are enabled.
void _expectEnabled(WidgetTester tester) {
  for (final finder in [
    find.ancestor(
      of: find.text('Install SDK'),
      matching: find.bySubtype<ButtonStyleButton>(),
    ),
    find.descendant(
      of: find.byKey(const ValueKey('tools-install')),
      matching: find.bySubtype<ButtonStyleButton>(),
    ),
  ]) {
    expect(finder, findsWidgets);
    final button = tester.widget<ButtonStyleButton>(finder.first);
    expect(button.onPressed, isNotNull, reason: '$finder');
  }
}

Future<void> _openRequirements(WidgetTester tester) async {
  await go(tester, 'Settings'); // the list is on Settings too
  await settle(tester, 3);
}

void main() {
  testWidgets(
    'on Free the setup steps of the requirements work too: setup is Free (owner 2026-11-12)',
    (tester) async {
      await _pump(tester);
      await _openRequirements(tester);
      _expectEnabled(tester);
      expect(find.byTooltip(_needsPro), findsNothing);
    },
  );

  testWidgets('with Pro the same steps are enabled and carry no Pro reason', (
    tester,
  ) async {
    final licence = await _pump(tester);
    await licence.activate(_proKey);
    await settle(tester, 3);
    await _openRequirements(tester);
    _expectEnabled(tester);
    expect(find.byTooltip(_needsPro), findsNothing);
  });

  testWidgets(
    'Install on Free installs the pinned Flutter like on Pro (setup is Free)',
    (tester) async {
      await _pump(tester);
      await _openRequirements(tester);
      await tester.tap(find.byKey(const ValueKey('tools-install')));
      await settle(tester, 12);
      final pinned = ToolchainLock.current.versionOf('flutter');
      final commands = [for (final s in _launcher.starts) s.arguments.join(' ')];
      expect(commands, contains('flutter sdk install $pinned'));
      expect(commands, contains('flutter sdk use $pinned'));
      expect(find.byTooltip(_needsPro), findsNothing);
    },
  );
}
