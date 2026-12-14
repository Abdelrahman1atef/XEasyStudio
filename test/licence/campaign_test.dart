import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/licence/licence_views.dart';
import 'package:xeasy_studio/src/licence/account_api.dart';
import 'package:xeasy_studio/src/licence/account_controller.dart';
import 'package:xeasy_studio/src/licence/entitlements.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';
import 'package:xeasy_studio/src/licence/trial_quota.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';

import '../support/fake_launcher.dart';
import '../support/fake_licence_provider.dart';

final _start = DateTime.utc(2026, 11, 20, 12);

CampaignSnapshot _campaign({
  bool active = true,
  DateTime? endsAt,
  DateTime? serverTime,
}) => CampaignSnapshot(
  active: active,
  serverTime: serverTime ?? _start,
  endsAt: endsAt,
);

/// A cache holding one server answer received at [_start].
LicenceCache _cache(
  LicenceStatus status, {
  String plan = 'trial',
  DateTime? endsAt,
  CampaignSnapshot? campaign,
  int paidMonths = 0,
}) => LicenceCache(
  providerId: 'supabase',
  keyLast4: '1234',
  last: LicenceResult(
    status: status,
    plan: plan,
    endsAt: endsAt ?? _start.add(const Duration(days: 5)),
    paidMonths: paidMonths,
    campaign: campaign,
  ),
  lastSuccessAt: _start,
  latestSeenAt: _start,
);

EffectiveLicence _derive(LicenceCache cache, {DateTime? now}) => deriveLicence(
  cache: cache,
  hasKey: true,
  now: now ?? _start,
  configuredProvider: 'supabase',
  configured: true,
);

void main() {
  group('campaign lifts only what a trial or an ended pass lacks', () {
    test('AC-046-1 a trial becomes Pro with the campaign flag', () {
      final e = _derive(_cache(LicenceStatus.trialing, campaign: _campaign()));
      expect(e.tier, Tier.pro);
      expect(e.state, LicenceState.pro);
      expect(e.campaign, isTrue);
      for (final feature in ProFeature.values) {
        expect(Entitlements.allows(e.tier, feature), isTrue);
      }
    });

    test('AC-046-2 an ended trial becomes Pro while the campaign runs', () {
      final cache = _cache(
        LicenceStatus.expired,
        endsAt: _start.subtract(const Duration(days: 1)),
        campaign: _campaign(),
      );
      final e = _derive(cache);
      expect(e.tier, Tier.pro);
      expect(e.campaign, isTrue);
      expect(e.reason, isNull);
    });

    test('AC-046-3 an expired pass becomes Pro; paid Pro is untouched', () {
      final expired = _derive(
        _cache(
          LicenceStatus.expired,
          plan: 'pro',
          endsAt: _start.subtract(const Duration(days: 1)),
          paidMonths: 1,
          campaign: _campaign(),
        ),
      );
      expect(expired.tier, Tier.pro);
      expect(expired.campaign, isTrue);

      final paid = _derive(
        _cache(
          LicenceStatus.activeNotRenewing,
          plan: 'pro',
          endsAt: DateTime.utc(2027, 11, 20),
          paidMonths: 12,
          campaign: _campaign(),
        ),
      );
      expect(paid.tier, Tier.pro);
      expect(paid.campaign, isFalse);
      expect(paid.endsAt, DateTime.utc(2027, 11, 20));
    });

    test('AC-046-4 Team is untouched', () {
      final e = _derive(
        _cache(
          LicenceStatus.active,
          plan: 'team',
          endsAt: DateTime.utc(2027, 11, 20),
          campaign: _campaign(),
        ),
      );
      expect(e.tier, Tier.team);
      expect(e.campaign, isFalse);
    });

    test('AC-046-5 revoked, suspended, invalid and limit stay blocked', () {
      for (final status in [
        LicenceStatus.revoked,
        LicenceStatus.suspended,
        LicenceStatus.invalid,
        LicenceStatus.limitReached,
      ]) {
        final e = _derive(_cache(status, campaign: _campaign()));
        expect(e.tier, Tier.free, reason: '$status');
        expect(e.state, LicenceState.lapsed, reason: '$status');
        expect(e.campaign, isFalse, reason: '$status');
      }
    });

    test('AC-046-6 the offline lock and another store stay as they are', () {
      final cache = _cache(LicenceStatus.trialing, campaign: _campaign());
      final late = _derive(cache, now: _start.add(const Duration(hours: 1)));
      expect(late.state, LicenceState.offlineLocked);
      expect(late.tier, Tier.free);
      expect(late.campaign, isFalse);

      final other = deriveLicence(
        cache: cache,
        hasKey: true,
        now: _start,
        configuredProvider: 'local',
        configured: true,
      );
      expect(other.reason, LicenceReason.otherStore);
      expect(other.campaign, isFalse);
    });

    test('AC-046-7 an inactive or missing campaign changes nothing', () {
      final trial = _derive(
        _cache(LicenceStatus.trialing, campaign: _campaign(active: false)),
      );
      expect(trial.tier, Tier.trial);
      expect(trial.campaign, isFalse);
      final none = _derive(_cache(LicenceStatus.trialing));
      expect(none.tier, Tier.trial);
      final ended = _derive(
        _cache(
          LicenceStatus.expired,
          endsAt: _start.subtract(const Duration(days: 1)),
          campaign: _campaign(active: false),
        ),
      );
      expect(ended.tier, Tier.free);
      expect(ended.reason, LicenceReason.trialEnded);
    });

    test('AC-046-8 no key and no successful check: no campaign', () {
      final cache = _cache(LicenceStatus.trialing, campaign: _campaign());
      expect(
        deriveLicence(
          cache: cache,
          hasKey: false,
          now: _start,
          configuredProvider: 'supabase',
          configured: true,
        ).tier,
        Tier.free,
      );
      cache.lastSuccessAt = null;
      expect(_derive(cache).tier, isNot(Tier.pro));
    });
  });

  group('the end of a campaign follows server time', () {
    final end = _start.add(const Duration(minutes: 20));

    test('AC-046-9 before the announced end it runs, after it it stops', () {
      final cache = _cache(
        LicenceStatus.trialing,
        campaign: _campaign(endsAt: end),
      );
      cache.last = LicenceResult(
        status: LicenceStatus.trialing,
        plan: 'trial',
        endsAt: _start.add(const Duration(days: 5)),
        campaign: _campaign(endsAt: end),
      );
      final inside = campaignRunning(
        cache.last!.campaign!,
        cache: cache,
        now: _start.add(const Duration(minutes: 10)),
      );
      final outside = campaignRunning(
        cache.last!.campaign!,
        cache: cache,
        now: _start.add(const Duration(minutes: 21)),
      );
      expect(inside, isTrue);
      expect(outside, isFalse);
    });

    test('AC-046-10 a device clock moved back does not extend it', () {
      final cache = _cache(
        LicenceStatus.trialing,
        campaign: _campaign(endsAt: end),
      );
      // The app saw the time pass the end; the clock is then set back.
      cache.latestSeenAt = _start.add(const Duration(minutes: 25));
      expect(
        campaignRunning(
          cache.last!.campaign!,
          cache: cache,
          now: _start.subtract(const Duration(days: 3)),
        ),
        isFalse,
      );
    });

    test(
      'AC-046-11 a skewed device clock is measured from the server time',
      () {
        // The answer carries server time _start; the device clock was a day
        // fast when it arrived, so lastSuccessAt is _start + 1 day locally.
        final cache = LicenceCache(
          providerId: 'supabase',
          last: LicenceResult(
            status: LicenceStatus.trialing,
            plan: 'trial',
            endsAt: _start.add(const Duration(days: 5)),
            campaign: _campaign(endsAt: end),
          ),
          lastSuccessAt: _start.add(const Duration(days: 1)),
          latestSeenAt: _start.add(const Duration(days: 1)),
        );
        expect(
          campaignRunning(
            cache.last!.campaign!,
            cache: cache,
            now: _start.add(const Duration(days: 1, minutes: 5)),
          ),
          isTrue,
        );
        expect(
          campaignRunning(
            cache.last!.campaign!,
            cache: cache,
            now: _start.add(const Duration(days: 1, minutes: 25)),
          ),
          isFalse,
        );
      },
    );
  });

  group('parsing and storage', () {
    test('AC-046-12 the server answer carries the campaign', () {
      final r = LocalLicenceProvider.parseValidate({
        'status': 'expired',
        'plan': 'trial',
        'expiresAt': 1,
        'campaign': {
          'active': true,
          'endsAt': null,
          'serverTime': _start.millisecondsSinceEpoch,
        },
      })!;
      expect(r.campaign!.active, isTrue);
      expect(r.campaign!.endsAt, isNull);
      expect(r.campaign!.serverTime, _start);
    });

    test('AC-046-13 a campaign without a server time is ignored', () {
      final r = LocalLicenceProvider.parseValidate({
        'status': 'expired',
        'plan': 'trial',
        'expiresAt': 1,
        'campaign': {'active': true},
      })!;
      expect(r.campaign, isNull);
    });

    test('AC-046-14 the "none" account answer keeps its campaign', () {
      final r = SupabaseAccountApi.parseAccountLicence({
        'status': 'none',
        'campaign': {
          'active': true,
          'serverTime': _start.millisecondsSinceEpoch,
          'endsAt': _start.add(const Duration(days: 9)).millisecondsSinceEpoch,
        },
      })!;
      expect(r.status, LicenceStatus.expired);
      expect(r.campaign!.endsAt, _start.add(const Duration(days: 9)));
    });

    test('AC-046-15 the cache round-trips the snapshot', () {
      final cache = _cache(
        LicenceStatus.trialing,
        campaign: _campaign(endsAt: _start.add(const Duration(days: 9))),
      );
      final back = LicenceCache.fromJson(cache.toJson());
      expect(back.last!.campaign!.active, isTrue);
      expect(back.last!.campaign!.serverTime, _start);
      expect(back.last!.campaign!.endsAt, _start.add(const Duration(days: 9)));
      expect(
        LicenceCache.fromJson(_cache(LicenceStatus.active).toJson())
            .last!
            .campaign,
        isNull,
      );
    });
  });

  group('the controller and the quota', () {
    test('AC-046-16 a trial gets Pro and no quota reservation', () async {
      var now = _start;
      final provider = FakeLicenceProvider(
        keys: {
          'TRIAL-AAAA-BBBB-1234': LicenceResult(
            status: LicenceStatus.trialing,
            plan: 'trial',
            endsAt: _start.add(const Duration(days: 2)),
            campaign: _campaign(),
          ),
        },
      );
      final licence = LicenceController(
        config: LicenceConfig.parse(url: 'https://licence.example'),
        keyStore: MemoryKeyStore(),
        provider: provider,
        clock: () => now,
        newMachineId: () => 'machine-1',
      );
      await licence.load();
      await licence.activate('TRIAL-AAAA-BBBB-1234');
      now = _start.add(const Duration(minutes: 1));
      expect(licence.effective.tier, Tier.pro);
      expect(licence.effective.campaign, isTrue);
      expect(licence.allows(ProFeature.buildRun), isTrue);

      var requests = 0;
      final quota = TrialQuota(
        baseUrl: Uri.parse('https://x.supabase.co'),
        publishableKey: 'k',
        account: _NoAccount(),
        licence: licence,
        http: (_, _, _) async {
          requests++;
          return (status: 500, body: null);
        },
      );
      final job = Job(
        title: 'Build',
        command: const ['flutter', 'build', '--ipa'],
        invocation: const XcrossInvocation.binary(),
        launcher: FakeLauncher(onStart: (p, _) async => p.exit(0)),
      );
      expect(await quota.authorize(job), isNull);
      expect(requests, 0);
    });

    test('AC-046-17 the card says the campaign line and no end date', () {
      final e = _derive(_cache(LicenceStatus.trialing, campaign: _campaign()));
      expect(licenceSummary(e, _start), campaignLine);
      expect(licenceBadgeLabel(e, _start), 'Pro: early access');
      final withEnd = _derive(
        _cache(
          LicenceStatus.trialing,
          campaign: _campaign(endsAt: DateTime.utc(2026, 12, 31)),
        ),
      );
      expect(licenceSummary(withEnd, _start), contains('2026'));
      // Without the campaign the trial wording is unchanged.
      final trial = _derive(_cache(LicenceStatus.trialing));
      expect(licenceSummary(trial, _start), startsWith('Trial:'));
    });
  });
}

class _NoAccount extends Fake implements AccountController {}
