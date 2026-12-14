import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/design_system.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';
import '../ui/app_test.dart' show settle, go;

const _proKey = 'PRO-CCCC-DDDD-5678';

class _Studio {
  _Studio(this.licence, this.provider, this.launcher);
  final LicenceController licence;
  final FakeLicenceProvider provider;
  final FakeLauncher launcher;
}

Future<_Studio> _pump(
  WidgetTester tester, {
  LicenceConfig? config,
  bool openSettings = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(1600, 4000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final launcher = FakeLauncher(
    onStart: (process, arguments) async => process.exit(0),
  );
  final provider = FakeLicenceProvider(
    keys: {
      _proKey: LicenceResult(
        status: LicenceStatus.activeNotRenewing,
        plan: 'pro',
        endsAt: DateTime.utc(2099, 1, 31),
        paidMonths: 1,
      ),
    },
  );
  final licence = LicenceController(
    config:
        config ??
        LicenceConfig.parse(
          url: 'https://licence.example',
          buyUrl: 'https://buy.example/pass',
        ),
    keyStore: MemoryKeyStore(),
    provider: provider,
  );
  await licence.load();
  final jobs = JobCenter(
    launcher: launcher,
    invocation: () => const XcrossInvocation.binary(),
  );
  await tester.pumpWidget(
    StudioApp(
      startupChecks: false,
      services: StudioServices(
        host: HostPlatform.current(),
        launcher: launcher,
        settings: Settings()..skipRequirementsAtLaunch = true,
        jobs: jobs,
        logs: LogSession(jobs, notifyEvery: Duration.zero),
        licence: licence,
      ),
    ),
  );
  await settle(tester);
  if (openSettings) {
    await go(tester, 'Settings');
    await settle(tester);
  }
  return _Studio(licence, provider, launcher);
}

Future<void> _activate(WidgetTester tester, String key) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Licence key'),
    '  $key  ',
  );
  await tester.tap(find.text('Activate'));
  await settle(tester);
}

void main() {
  testWidgets('AC-034-26 the Licence card is first on Settings, Free', (
    tester,
  ) async {
    await _pump(tester);
    final licence = tester.getTopLeft(find.text('Licence').first);
    final cli = tester.getTopLeft(find.text('xcross command-line tool'));
    expect(licence.dy, lessThan(cli.dy));
    expect(find.textContaining('Free: setup, devices'), findsOneWidget);
    expect(find.textContaining('team-key sign-in'), findsOneWidget);
    expect(find.textContaining('Pro adds Build & Run'), findsOneWidget);
    expect(find.textContaining('signing, release'), findsNothing);
    expect(find.text('Start the 14-day trial'), findsOneWidget);
    expect(find.text('Buy a pass'), findsOneWidget);
    expect(find.text('Check now'), findsNothing);
  });

  testWidgets(
    'AC-034-7 AC-034-13 activating shows Pro, the masked key, no full key',
    (tester) async {
      final studio = await _pump(tester);
      await _activate(tester, _proKey);
      expect(studio.licence.effective.state, LicenceState.pro);
      expect(find.text('Pro until 2099-01-31.'), findsOneWidget);
      expect(find.text('â€¢â€¢â€¢â€¢ 5678'), findsOneWidget);
      expect(find.textContaining(_proKey), findsNothing);
      expect(find.text('Check now'), findsOneWidget);
      expect(find.text('Deactivate this machine'), findsOneWidget);
    },
  );

  testWidgets('AC-034-10 a refused key says why and changes nothing', (
    tester,
  ) async {
    final studio = await _pump(tester);
    await _activate(tester, 'WRONG');
    expect(find.textContaining('not valid'), findsOneWidget);
    expect(studio.licence.hasKey, isFalse);
  });

  testWidgets('AC-034-27 the status bar shows the plan and opens Settings', (
    tester,
  ) async {
    final studio = await _pump(tester, openSettings: false);
    Finder badge(String label) => find.descendant(
      of: find.byTooltip('Licence'),
      matching: find.text(label),
    );
    expect(badge('Free'), findsOneWidget);
    await studio.licence.activate(_proKey);
    await settle(tester);
    expect(badge('Pro'), findsOneWidget);
    await tester.tap(badge('Pro'));
    await settle(tester);
    expect(find.text('Licence'), findsWidgets);
    expect(find.text('Pro until 2099-01-31.'), findsOneWidget);
  });

  testWidgets('AC-034-29 About and data says where the licence key is kept', (
    tester,
  ) async {
    await _pump(tester);
    final where = find.textContaining(
      'licence key is kept in protected system storage',
    );
    // "About and data" is the last card of a long page: scroll to it.
    await tester.scrollUntilVisible(
      where,
      400,
      scrollable: find
          .descendant(
            of: find.byType(WorkspaceLayout),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(where, findsOneWidget);
    expect(find.textContaining('never stores passwords or keys'), findsNothing);
  });

  testWidgets('AC-034-30 deactivating asks first, then goes back to Free', (
    tester,
  ) async {
    final studio = await _pump(tester);
    await _activate(tester, _proKey);
    await tester.tap(find.text('Deactivate this machine'));
    await settle(tester);
    expect(find.text('Deactivate this machine?'), findsOneWidget);
    await tester.tap(find.text('Deactivate'));
    await settle(tester);
    expect(studio.licence.hasKey, isFalse);
    expect(studio.provider.calls.last.op, 'deactivate');
    expect(find.textContaining('This machine was released'), findsOneWidget);
  });

  testWidgets('AC-034-31 a failed release offers "Remove anyway", confirmed', (
    tester,
  ) async {
    final studio = await _pump(tester);
    await _activate(tester, _proKey);
    studio.provider.deactivateReachable = false;
    await tester.tap(find.text('Deactivate this machine'));
    await settle(tester);
    await tester.tap(find.text('Deactivate'));
    await settle(tester);
    expect(find.text('Remove the key from this machine anyway?'), findsOne);
    await tester.tap(find.text('Remove anyway'));
    await settle(tester);
    expect(studio.licence.hasKey, isFalse);
    expect(find.textContaining('slot stays taken'), findsOneWidget);
  });

  testWidgets('AC-034L-1 the trial dialog asks for an email', (tester) async {
    final studio = await _pump(tester);
    await tester.tap(find.text('Start the 14-day trial'));
    await settle(tester);
    expect(find.text('Email me a trial key'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Email'),
      'dev@example.com',
    );
    await tester.tap(find.text('Email me a trial key'));
    await settle(tester);
    expect(find.text('Email me a trial key'), findsNothing);
    expect(studio.provider.calls.single.op, 'trial');
    expect(find.textContaining('We emailed your 14-day trial key'), findsOne);
  });

  testWidgets('"Buy a pass" opens the buy page in the browser', (tester) async {
    final studio = await _pump(tester);
    await tester.tap(find.text('Buy a pass'));
    await settle(tester);
    expect(studio.launcher.opened, ['https://buy.example/pass']);
  });

  testWidgets('A developer build shows no key field and says so', (
    tester,
  ) async {
    await _pump(tester, config: LicenceConfig.parse(off: true));
    expect(find.textContaining('Developer build: everything'), findsOne);
    expect(find.widgetWithText(TextField, 'Licence key'), findsNothing);
    expect(find.text('Developer build'), findsWidgets);
  });
}
