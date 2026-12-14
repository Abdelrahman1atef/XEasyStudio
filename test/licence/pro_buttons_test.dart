// refused after the click.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/app.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/design_system.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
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
const _needsPro =
    'Needs Pro. Start the 14-day trial or enter a licence key in Settings.';

void main() {
  test(
    'every Pro feature unlocks together, so one lock reason covers them all',
    () {
      for (final tier in Tier.values) {
        final answers = {
          for (final f in ProFeature.values) Entitlements.allows(tier, f),
        };
        expect(
          answers,
          hasLength(1),
          reason: 'tier ${tier.name} must treat all Pro features alike',
        );
      }
      expect(Entitlements.allows(Tier.free, ProFeature.buildRun), isFalse);
      expect(Entitlements.allows(Tier.pro, ProFeature.buildRun), isTrue);
    },
  );

  group('gated buttons', () {
    late Directory project;
    setUp(() {
      project = Directory.systemTemp.createTempSync('studio-pro-buttons-');
      File('${project.path}/pubspec.yaml').writeAsStringSync('name: demo\n');
      Directory('${project.path}/ios').createSync();
    });
    tearDown(() => project.deleteSync(recursive: true));

    Future<LicenceController> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1500, 3400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final launcher = FakeLauncher(
        onStart: (process, arguments) async => process.exit(0),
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
          startupChecks: false,
          services: StudioServices(
            host: HostPlatform.current(),
            launcher: launcher,
            settings: Settings()
              ..skipRequirementsAtLaunch = true
              ..projectPath = project.path,
            jobs: jobs,
            logs: LogSession(jobs, notifyEvery: Duration.zero),
            licence: licence,
          ),
        ),
      );
      await settle(tester);
      return licence;
    }

    testWidgets(
      'on Free: Build & Run and Build IPA say "Needs Pro" and cannot be pressed',
      (tester) async {
        await pump(tester);
        await go(tester, 'Build & Run');
        await settle(tester, 4);
        for (final label in ['Build & Run', 'Build IPA']) {
          final b = tester.widget<XButton>(
            find
                .byWidgetPredicate((w) => w is XButton && w.label == label)
                .first,
          );
          expect(b.gated, isTrue, reason: label);
        }
        // The visible result: a disabled Material button with the reason as tooltip.
        expect(find.byTooltip(_needsPro), findsWidgets);
        final material = tester.widget<ButtonStyleButton>(
          find
              .ancestor(
                of: find.text('Build IPA'),
                matching: find.bySubtype<ButtonStyleButton>(),
              )
              .first,
        );
        expect(material.onPressed, isNull);
      },
    );

    testWidgets(
      'on Free: the Release page actions are locked with the same reason',
      (tester) async {
        await pump(tester);
        await go(tester, 'Release');
        await settle(tester, 4);
        for (final label in ['Upload', 'Submit for review']) {
          final material = tester.widget<ButtonStyleButton>(
            find
                .ancestor(
                  of: find.text(label),
                  matching: find.bySubtype<ButtonStyleButton>(),
                )
                .first,
          );
          expect(material.onPressed, isNull, reason: label);
        }
        expect(find.byTooltip(_needsPro), findsWidgets);
      },
    );

    testWidgets(
      'free actions stay free on a locked page (Run checks, Refresh)',
      (tester) async {
        await pump(tester);
        await go(tester, 'Release');
        await settle(tester, 4);
        final material = tester.widget<ButtonStyleButton>(
          find
              .ancestor(
                of: find.text('Run checks'),
                matching: find.bySubtype<ButtonStyleButton>(),
              )
              .first,
        );
        expect(
          material.onPressed,
          isNotNull,
          reason: 'the doctor is free on every plan',
        );
      },
    );

    testWidgets(
      'with Pro the same buttons are enabled again, with no lock tooltip',
      (tester) async {
        final licence = await pump(tester);
        await licence.activate(_proKey);
        await settle(tester, 4);
        await go(tester, 'Build & Run');
        await settle(tester, 4);
        expect(find.byTooltip(_needsPro), findsNothing);
        final material = tester.widget<ButtonStyleButton>(
          find
              .ancestor(
                of: find.text('Build IPA'),
                matching: find.bySubtype<ButtonStyleButton>(),
              )
              .first,
        );
        expect(material.onPressed, isNotNull);
      },
    );
  });
}
