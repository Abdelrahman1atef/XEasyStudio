import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/account/online_gate.dart';
import 'package:xeasy_studio/src/licence/account_controller.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';

import '../support/fake_licence_provider.dart';
// no network.

final _t0 = DateTime.utc(2026, 11, 10, 12);

class _Account implements AccountLicenceSource {
  ProviderReply<LicenceResult> reply = Answered(
    LicenceResult(
      status: LicenceStatus.activeNotRenewing,
      plan: 'pro',
      endsAt: DateTime.utc(2027, 11, 10),
      paidMonths: 1,
    ),
  );
  int calls = 0;

  @override
  bool signedIn = true;

  @override
  String? get email => 'a@example.com';

  @override
  Future<ProviderReply<LicenceResult>> licence({
    required String machineId,
    bool move = false,
  }) async {
    calls++;
    return reply;
  }

  @override
  Future<void> releaseMachine({required String machineId}) async {}

  @override
  Future<void> signOut({required String machineId}) async {}
}

class _Rig {
  _Rig() {
    controller = LicenceController(
      config: LicenceConfig.parse(
        supabaseUrl: 'https://x.supabase.co',
        supabaseKey: 'sb_publishable_x',
      ),
      keyStore: MemoryKeyStore(),
      provider: FakeLicenceProvider(),
      account: account,
      clock: () => now,
      monotonic: () => elapsed,
      newMachineId: () => 'machine-1',
    );
  }

  final account = _Account();
  late final LicenceController controller;
  DateTime now = _t0;
  Duration elapsed = Duration.zero;

  void pass(Duration d) {
    now = now.add(d);
    elapsed += d;
  }
}

void main() {
  test(
    'AC-041-1 no network at launch: only the "needs internet" state',
    () async {
      final rig = _Rig();
      rig.account.reply = const Unreachable('no connection');
      await rig.controller.load();
      expect(rig.controller.online, OnlineStatus.checking);
      await rig.controller.checkNow();
      expect(rig.controller.online, OnlineStatus.needsInternet);
      expect(rig.controller.serverDown, isFalse);

      // The network returns: Retry opens it.
      rig.account.reply = Answered(
        LicenceResult(
          status: LicenceStatus.activeNotRenewing,
          plan: 'pro',
          endsAt: DateTime.utc(2027, 11, 10),
          paidMonths: 1,
        ),
      );
      await rig.controller.checkNow();
      expect(rig.controller.online, OnlineStatus.online);
    },
  );

  test('a server error at launch says the server is not answering', () async {
    final rig = _Rig();
    rig.account.reply = const Unreachable('HTTP 503');
    await rig.controller.load();
    await rig.controller.checkNow();
    expect(rig.controller.online, OnlineStatus.needsInternet);
    expect(rig.controller.serverDown, isTrue);
  });

  test(
    'AC-041-1 an old licence on disk gives no way in without the check',
    () async {
      final dir = Directory.systemTemp.createTempSync('online_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/licence.json');
      final first = _Rig();
      final withFile = LicenceController(
        config: first.controller.config,
        keyStore: MemoryKeyStore(),
        provider: FakeLicenceProvider(),
        account: first.account,
        cacheFile: file,
        clock: () => first.now,
        monotonic: () => first.elapsed,
        newMachineId: () => 'machine-1',
      );
      await withFile.load();
      await withFile.checkNow(); // a good check, written to disk
      expect(withFile.online, OnlineStatus.online);

      // A new run a day later, with no network: the cached answer is not used.
      final later = _Rig()..pass(const Duration(days: 1));
      final reopened = LicenceController(
        config: later.controller.config,
        keyStore: MemoryKeyStore(),
        provider: FakeLicenceProvider(),
        account: later.account..reply = const Unreachable('no connection'),
        cacheFile: file,
        clock: () => later.now,
        monotonic: () => later.elapsed,
        newMachineId: () => 'machine-1',
      );
      await reopened.load();
      await reopened.checkNow();
      expect(reopened.online, OnlineStatus.needsInternet);
      expect(reopened.effective.tier, Tier.free);
    },
  );

  testWidgets(
    'AC-041-2 the heartbeat runs every 15 minutes; a revoke applies at the next',
    (tester) async {
      final rig = _Rig();
      // In the test zone, so the heartbeat timer runs on the fake clock.
      await rig.controller.start();
      expect(rig.account.calls, 1);
      expect(rig.controller.effective.tier, Tier.pro);

      rig.account.reply = const Answered(
        LicenceResult(status: LicenceStatus.revoked),
      );
      rig.pass(const Duration(minutes: 14));
      await tester.pump(const Duration(minutes: 14));
      expect(rig.account.calls, 1, reason: 'not before 15 minutes');

      rig.pass(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(rig.account.calls, 2);
      expect(rig.controller.effective.tier, Tier.free);
      expect(rig.controller.effective.reason, LicenceReason.revoked);
      expect(rig.controller.notice, isNotNull);
      rig.controller.dispose();
    },
  );

  test('AC-041-3 banner, then lock after 30 minutes, then unlock', () async {
    final rig = _Rig();
    await rig.controller.load();
    await rig.controller.checkNow();
    expect(rig.controller.online, OnlineStatus.online);

    rig.account.reply = const Unreachable('no connection');
    rig.pass(const Duration(minutes: 10));
    await rig.controller.checkNow();
    expect(rig.controller.online, OnlineStatus.offlineBanner);
    expect(rig.controller.onlineMinutesLeft, 20);
    expect(rig.controller.effective.tier, Tier.pro);

    rig.pass(const Duration(minutes: 21));
    await rig.controller.checkNow();
    expect(rig.controller.online, OnlineStatus.locked);

    rig.account.reply = Answered(
      LicenceResult(
        status: LicenceStatus.activeNotRenewing,
        plan: 'pro',
        endsAt: DateTime.utc(2027, 11, 10),
        paidMonths: 1,
      ),
    );
    await rig.controller.checkNow();
    expect(rig.controller.online, OnlineStatus.online);
  });

  testWidgets('AC-041-1 AC-041-3 the screens: launch, banner, lock', (
    tester,
  ) async {
    final rig = _Rig();
    rig.account.reply = const Unreachable('no connection');
    var builds = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: xLightTheme(),
        home: OnlineGate(
          licence: rig.controller,
          child: Builder(
            builder: (_) {
              builds++;
              return const Text('the app', key: ValueKey('app'));
            },
          ),
        ),
      ),
    );
    // Before the check has run: only the checking screen.
    expect(find.text('Checking your sign-in and licenceâ€¦'), findsOneWidget);
    expect(find.byKey(const ValueKey('app')), findsNothing);

    await tester.runAsync(() => rig.controller.checkNow());
    await tester.pump();
    expect(find.textContaining('needs an internet connection'), findsOneWidget);
    expect(find.byKey(const ValueKey('online-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('app')), findsNothing);
    expect(builds, 0);

    // Retry with the network back: the app opens, with no banner.
    rig.account.reply = Answered(
      LicenceResult(
        status: LicenceStatus.activeNotRenewing,
        plan: 'pro',
        endsAt: DateTime.utc(2027, 11, 10),
        paidMonths: 1,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('online-retry')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('app')), findsOneWidget);
    expect(find.byKey(const ValueKey('offline-banner')), findsNothing);

    // The connection drops: the banner shows and the app stays.
    rig.account.reply = const Unreachable('no connection');
    rig.pass(const Duration(minutes: 5));
    await tester.runAsync(() => rig.controller.checkNow());
    await tester.pump();
    expect(find.byKey(const ValueKey('offline-banner')), findsOneWidget);
    expect(find.byKey(const ValueKey('app')), findsOneWidget);

    // 30 minutes later it locks, and the app stays mounted underneath.
    rig.pass(const Duration(minutes: 31));
    await tester.runAsync(() => rig.controller.checkNow());
    await tester.pump();
    expect(find.byKey(const ValueKey('online-retry')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('app'), skipOffstage: false),
      findsOneWidget,
    );
    expect(find.textContaining('more than 30 minutes'), findsOneWidget);
  });

  testWidgets(
    'an HTTP refusal is a service error; a successful retry opens the app',
    (tester) async {
      final rig = _Rig();
      rig.account.reply = const Unreachable('HTTP 400');
      await rig.controller.load();
      await tester.runAsync(() => rig.controller.checkNow());
      await tester.pumpWidget(
        MaterialApp(
          theme: xLightTheme(),
          home: OnlineGate(
            licence: rig.controller,
            child: const Text('the app'),
          ),
        ),
      );
      expect(
        find.textContaining('could not verify your licence'),
        findsOneWidget,
      );
      expect(find.textContaining('HTTP 400'), findsOneWidget);
      expect(
        find.text('Connect to the internet, then try again.'),
        findsNothing,
      );
      rig.account.reply = const Answered(
        LicenceResult(status: LicenceStatus.trialing, plan: 'trial'),
      );
      await tester.tap(find.byKey(const ValueKey('online-retry')));
      await tester.pump();
      await tester.pump();
      expect(find.text('the app'), findsOneWidget);
      expect(rig.controller.serviceResponded, isFalse);
      expect(rig.controller.serviceFailureMessage, isNull);
      rig.controller.dispose();
    },
  );

  test('AC-041-4 no 7-day offline grace is left in lib', () {
    final hits = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync();
      if (RegExp(
        r'offlineGrace|graceOver|graceLeft|7 days|seven days|Duration\(days: 7\)',
      ).hasMatch(text)) {
        hits.add(entity.path);
      }
    }
    expect(hits, isEmpty);
  });

  test('AC-041-5 the CLI layer never reads the licence or the online gate', () {
    for (final entity in Directory('lib/src/cli').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync();
      expect(
        text.contains("licence/licence_controller"),
        isFalse,
        reason: entity.path,
      );
      expect(text.contains('OnlineStatus'), isFalse, reason: entity.path);
    }
  });
}
