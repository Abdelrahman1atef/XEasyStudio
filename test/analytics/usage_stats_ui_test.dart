// line on the sign-in screen.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/app_controller.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/account/sign_in_gate.dart';
import 'package:xeasy_studio/src/analytics/app_events.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/licence/account_api.dart';
import 'package:xeasy_studio/src/licence/account_controller.dart';
import 'package:xeasy_studio/src/licence/campaign_status.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';
import 'package:xeasy_studio/src/state/log_session.dart';

import '../support/fake_launcher.dart';
import '../ui/app_test.dart' show settle, go;

class _Api implements AccountApi {
  @override
  Future<AuthReply<void>> sendCode(String email) async => const AuthOk(null);
  @override
  Future<AuthReply<AuthSession>> verifyCode({
    required String email,
    required String code,
  }) async => const AuthRefused(AuthFailure.badCode);
  @override
  Future<AuthReply<AuthSession>> refresh(String r) async =>
      const AuthRefused(AuthFailure.signedOut);
  @override
  Future<AuthReply<LicenceResult>> licence({
    required String accessToken,
    required String machineId,
    String? name,
    String? os,
    bool move = false,
  }) async => throw UnimplementedError();
  @override
  Future<void> signOutMachine({
    required String accessToken,
    required String machineId,
  }) async {}
}

PublicCampaignController _campaign(
  Future<({int status, Object? body})> Function(Uri, Map<String, String>) http,
) => PublicCampaignController(
  baseUrl: Uri.parse('https://example.test'),
  publishableKey: 'public',
  http: http,
  timeout: const Duration(milliseconds: 200),
);

Widget _gate(PublicCampaignController? campaign) => MaterialApp(
  theme: xLightTheme(),
  home: SignInGate(
    account: AccountController(api: _Api(), store: MemoryKeyStore()),
    campaign: campaign,
  ),
);

const _line =
    'XEasyStudio Pro is available for free during our early-access period. '
    'Explore every feature with no payment required.';

void main() {
  test('AC-046-33 the statistics switch defaults on and is saved', () async {
    final dir = await Directory.systemTemp.createTemp('studio-stats');
    addTearDown(() => dir.delete(recursive: true));
    final settings = await Settings.load(dir.path);
    expect(settings.shareUsageStats, isTrue);
    await settings.update((s) => s.shareUsageStats = false);
    expect((await Settings.load(dir.path)).shareUsageStats, isFalse);
    await settings.update((s) => s.shareUsageStats = true);
    expect((await Settings.load(dir.path)).shareUsageStats, isTrue);
  });

  testWidgets(
    'AC-046-34 Settings has the switch, says what is and is not sent',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1600, 4000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final launcher = FakeLauncher(
        onStart: (process, arguments) async {
          if (arguments.join(' ') == '--version') {
            process.out('xcross 9.9.9-test');
          }
          await process.exit(0);
        },
      );
      final settings = Settings()..skipRequirementsAtLaunch = true;
      final jobs = JobCenter(
        launcher: launcher,
        invocation: () => const XcrossInvocation.binary(),
      );
      await tester.pumpWidget(
        StudioApp(
          services: StudioServices(
            host: HostPlatform.current(),
            launcher: launcher,
            settings: settings,
            jobs: jobs,
            logs: LogSession(jobs, notifyEvery: Duration.zero),
          ),
        ),
      );
      await settle(tester);
      await go(tester, 'Settings');
      await settle(tester);
      final card = find.byKey(const ValueKey('settings-usage-stats'));
      await tester.scrollUntilVisible(
        card,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await settle(tester, 2);
      expect(card, findsOneWidget);
      expect(
        find.descendant(
          of: card,
          matching: find.text('Share anonymous usage statistics'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.textContaining('Never sent')),
        findsOneWidget,
      );
      expect(settings.shareUsageStats, isTrue);
      await tester.tap(
        find.descendant(of: card, matching: find.byType(Switch)),
      );
      await settle(tester, 2);
      expect(settings.shareUsageStats, isFalse);
    },
  );

  testWidgets(
    'AC-046-35 pages and sign-in results are sent once, and not when off',
    (tester) async {
      final sent = <Map<String, Object?>>[];
      var on = true;
      final launcher = FakeLauncher(onStart: (p, a) async => p.exit(0));
      final settings = Settings()..skipRequirementsAtLaunch = true;
      final jobs = JobCenter(
        launcher: launcher,
        invocation: () => const XcrossInvocation.binary(),
      );
      final account = AccountController(api: _Api(), store: MemoryKeyStore());
      final services = StudioServices(
        host: HostPlatform.current(),
        launcher: launcher,
        settings: settings,
        jobs: jobs,
        account: account,
        logs: LogSession(jobs, notifyEvery: Duration.zero),
        events: AppEvents(
          baseUrl: Uri.parse('https://example.test'),
          publishableKey: 'public',
          accessToken: () async => null,
          enabled: () => on,
          appVersion: 'v',
          os: 'windows',
          http: (url, body, headers) async {
            sent.add(body);
            return (status: 204, body: null);
          },
        ),
      );
      Future<void> flush() => tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      services.app.go(Destination.icons);
      services.app.go(Destination.overview);
      services.app.go(Destination.icons);
      await flush();
      expect(
        [for (final b in sent) (b['props']! as Map)['feature']],
        ['icons', 'overview'],
      );
      // A wrong code is an auth_fail.
      await account.sendCode('a@b.co');
      await account.verify('000000');
      await flush();
      expect(sent.map((b) => b['event']), contains('auth_fail'));
      final before = sent.length;
      on = false;
      services.app.go(Destination.settings);
      await flush();
      expect(sent, hasLength(before));
    },
  );

  test(
    'AC-046-36 the public campaign answer: end only when showEnd is set',
    () {
      expect(PublicCampaign.fromServer(null).active, isFalse);
      expect(PublicCampaign.fromServer({'active': false}).active, isFalse);
      expect(PublicCampaign.fromServer('x').active, isFalse);
      final open = PublicCampaign.fromServer({
        'active': true,
        'endsAt': 1760000000000,
        'showEnd': false,
      });
      expect(open.active, isTrue);
      expect(open.endsAt, isNull);
      final dated = PublicCampaign.fromServer({
        'active': true,
        'endsAt': 1760000000000,
        'showEnd': true,
      });
      expect(
        dated.endsAt,
        DateTime.fromMillisecondsSinceEpoch(1760000000000, isUtc: true),
      );
    },
  );

  test('AC-046-37 the campaign status fails closed', () async {
    Uri? asked;
    Map<String, String>? headers;
    final ok = _campaign((url, h) async {
      asked = url;
      headers = h;
      return (status: 200, body: {'active': true, 'showEnd': false});
    });
    await ok.load();
    expect(ok.current.active, isTrue);
    expect(asked!.path, '/functions/v1/campaign-status');
    expect(headers, {'apikey': 'public'});
    for (final failing
        in <
          Future<({int status, Object? body})> Function(
            Uri,
            Map<String, String>,
          )
        >[
          (u, h) async => (status: 500, body: {'active': true}),
          (u, h) async => throw const SocketException('offline'),
          (u, h) async => (status: 200, body: 'garbage'),
          (u, h) =>
              Completer<({int status, Object? body})>().future, // never answers
        ]) {
      final c = _campaign(failing);
      await c.load();
      expect(c.current.active, isFalse);
    }
  });

  testWidgets(
    'AC-046-38 the sign-in screen shows the early-access line only when it runs',
    (tester) async {
      final running = _campaign(
        (u, h) async => (status: 200, body: {'active': true, 'showEnd': false}),
      );
      await tester.pumpWidget(_gate(running));
      expect(find.text(_line), findsNothing); // no answer yet
      await tester.runAsync(running.load);
      await tester.pump();
      expect(find.text(_line), findsOneWidget);
      expect(find.textContaining('ends'), findsNothing);

      final off = _campaign(
        (u, h) async => (status: 200, body: {'active': false}),
      );
      await tester.pumpWidget(_gate(off));
      await tester.runAsync(off.load);
      await tester.pump();
      expect(find.text(_line), findsNothing);
      await tester.pumpWidget(_gate(null));
      expect(find.text(_line), findsNothing);

      final dated = _campaign(
        (u, h) async => (
          status: 200,
          body: {'active': true, 'showEnd': true, 'endsAt': 1760000000000},
        ),
      );
      await tester.pumpWidget(_gate(dated));
      await tester.runAsync(dated.load);
      await tester.pump();
      expect(
        find.textContaining('Early access ends 2025-10-09'),
        findsOneWidget,
      );
    },
  );
}
