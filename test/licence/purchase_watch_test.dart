// window regains focus (and every 5 minutes for 30 minutes in the running app).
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
import 'package:xeasy_studio/src/licence/licence_state.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';
import '../ui/app_test.dart' show settle, go;

const _key = 'TRIAL-AAAA-BBBB-1234';

LicenceResult _trial() => LicenceResult(
  status: LicenceStatus.trialing,
  plan: 'trial',
  endsAt: DateTime.utc(2099),
  paidMonths: 0,
);

LicenceResult _pro() => LicenceResult(
  status: LicenceStatus.activeNotRenewing,
  plan: 'pro',
  endsAt: DateTime.utc(2099),
  paidMonths: 1,
);

({
  LicenceController licence,
  FakeLicenceProvider provider,
  DateTime Function() now,
  void Function(Duration) advance,
})
_rig() {
  var now = DateTime.utc(2026, 11, 9, 12);
  final provider = FakeLicenceProvider(keys: {_key: _trial()});
  final licence = LicenceController(
    config: LicenceConfig.parse(
      url: 'https://licence.example',
      buyUrl: 'https://buy.example/pass',
      buildDate: '2026-11-01',
    ),
    keyStore: MemoryKeyStore(),
    provider: provider,
    clock: () => now,
  );
  return (
    licence: licence,
    provider: provider,
    now: () => now,
    advance: (d) => now = now.add(d),
  );
}

int _validates(FakeLicenceProvider p) =>
    p.calls.where((c) => c.op == 'validate').length;

void main() {
  group('LicenceController purchase watch', () {
    test('focus after "Buy a pass" finds the new pass; Pro appears with no key to paste', () async {
      final r = _rig();
      await r.licence.load();
      await r.licence.activate(_key);
      expect(r.licence.effective.state, LicenceState.trial);
      final before = _validates(r.provider);
      r.licence.startPurchaseWatch();
      expect(r.licence.watchingForPurchase, isTrue);
      r.provider.keys[_key] =
          _pro(); // the server upgraded the licence after payment
      await r.licence.onWindowFocused();
      expect(_validates(r.provider), before + 1);
      expect(r.licence.effective.state, LicenceState.pro);
    });

    test('without a purchase in progress, focus sends nothing', () async {
      final r = _rig();
      await r.licence.load();
      await r.licence.activate(_key);
      final before = _validates(r.provider);
      await r.licence.onWindowFocused();
      expect(_validates(r.provider), before);
    });

    test('the watch ends after 30 minutes', () async {
      final r = _rig();
      await r.licence.load();
      await r.licence.activate(_key);
      r.licence.startPurchaseWatch();
      r.advance(const Duration(minutes: 29));
      expect(r.licence.watchingForPurchase, isTrue);
      r.advance(const Duration(minutes: 2));
      expect(r.licence.watchingForPurchase, isFalse);
      final before = _validates(r.provider);
      await r.licence.onWindowFocused();
      expect(_validates(r.provider), before, reason: 'too late to look');
    });

    test('buying again restarts the 30 minutes', () async {
      final r = _rig();
      await r.licence.load();
      r.licence.startPurchaseWatch();
      r.advance(const Duration(minutes: 25));
      r.licence.startPurchaseWatch();
      r.advance(const Duration(minutes: 25));
      expect(r.licence.watchingForPurchase, isTrue);
    });
  });

  testWidgets(
    '"Buy a pass" opens the page and starts the watch; the window coming back checks',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1500, 3200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final r = _rig();
      await r.licence.load();
      await r.licence.activate(_key);
      final launcher = FakeLauncher(
        onStart: (process, arguments) async => process.exit(0),
      );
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
            licence: r.licence,
          ),
        ),
      );
      await settle(tester);
      await go(tester, 'Settings');
      await tester.tap(find.text('Buy a pass'));
      await settle(tester, 3);
      expect(launcher.opened, ['https://buy.example/pass']);
      expect(r.licence.watchingForPurchase, isTrue);
      final before = _validates(r.provider);
      r.provider.keys[_key] = _pro();
      // The user comes back from the browser: the window regains focus.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester, 6);
      expect(_validates(r.provider), before + 1);
      expect(r.licence.effective.state, LicenceState.pro);
      // The Licence card now shows Pro without the buyer pasting anything.
      expect(find.text('Pro'), findsWidgets);
    },
  );
}
