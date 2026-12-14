import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/analytics/app_events.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/licence/entitlements.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';
import 'package:xeasy_studio/src/state/job.dart';

import '../support/fake_launcher.dart';

typedef _Sent = ({
  Uri url,
  Map<String, Object?> body,
  Map<String, String> headers,
});

AppEvents _events(
  List<_Sent> sent, {
  bool enabled = true,
  String? token,
  DateTime Function()? now,
  int maxPerMinute = 30,
  Object? failWith,
}) => AppEvents(
  baseUrl: Uri.parse('https://example.test'),
  publishableKey: 'public',
  accessToken: () async => token,
  enabled: () => enabled,
  appVersion: '2026-11-18',
  os: 'windows',
  now: now,
  maxPerMinute: maxPerMinute,
  http: (url, body, headers) async {
    if (failWith != null) throw failWith;
    sent.add((url: url, body: body, headers: headers));
    return (status: 204, body: null);
  },
);

Job _job(List<String> command, JobStatus status) => Job(
  title: 'x',
  command: command,
  invocation: const XcrossInvocation.binary(),
  launcher: FakeLauncher(),
)..status = status;

void main() {
  test('AC-046-23 only the closed vocabulary builds a body', () {
    final events = _events([]);
    final ok = events.body('workflow', {
      'workflow': 'build',
      'outcome': 'failed',
    });
    expect(ok, {
      'event': 'workflow',
      'appVersion': '2026-11-18',
      'os': 'windows',
      'props': {'workflow': 'build', 'outcome': 'failed'},
    });
    // Unknown event, unknown key, unknown value: dropped, not trimmed.
    expect(events.body('login_password'), isNull);
    expect(events.body('workflow', {'path': r'C:\Users\me\app'}), isNull);
    expect(events.body('workflow', {'workflow': 'deploy_to_prod'}), isNull);
    expect(events.body('workflow', {'outcome': 'ok'}), isNull);
    expect(
      events.body('app_error', {'errorClass': 'boom: /home/me/x'}),
      isNull,
    );
    expect(events.body('pro_feature_use', {'via': 'gift'}), isNull);
    expect(
      events.body('feature_use', {'feature': 'my-secret-project'}),
      isNull,
    );
    expect(events.body('feature_use', {'feature': 'icons'}), isNotNull);
    expect(events.body('feature_use', {'feature': 'buildRun'}), isNotNull);
    // Nothing in a body can carry free text.
    expect(jsonEncode(ok), isNot(contains('/')));
  });

  test('AC-046-24 nothing is sent while the user has it turned off', () async {
    final sent = <_Sent>[];
    expect(await _events(sent, enabled: false).send('app_launch'), isFalse);
    expect(sent, isEmpty);
    expect(await _events(sent).send('app_launch'), isTrue);
    expect(sent, hasLength(1));
  });

  test('AC-046-25 anonymous before sign-in, authenticated after', () async {
    final sent = <_Sent>[];
    await _events(sent).send('app_launch');
    await _events(sent, token: 'session').send('auth_success');
    expect(sent[0].url.path, '/functions/v1/app-event');
    expect(sent[0].headers['apikey'], 'public');
    expect(sent[0].headers.containsKey('authorization'), isFalse);
    expect(sent[1].headers['authorization'], 'Bearer session');
    expect(sent[1].headers['apikey'], 'public');
  });

  test('AC-046-26 at most maxPerMinute events a minute', () async {
    var t = DateTime.utc(2026, 11, 18, 12);
    final sent = <_Sent>[];
    final events = _events(sent, maxPerMinute: 3, now: () => t);
    for (var i = 0; i < 5; i++) {
      await events.send('app_launch');
    }
    expect(sent, hasLength(3));
    t = t.add(const Duration(seconds: 61));
    expect(await events.send('app_launch'), isTrue);
    expect(sent, hasLength(4));
  });

  test('AC-046-27 a failing or throwing request never throws', () async {
    final sent = <_Sent>[];
    final events = _events(sent, failWith: StateError('offline'));
    expect(await events.send('app_launch'), isFalse);
    events.launch(); // fire and forget
    await Future<void>.delayed(Duration.zero);
    expect(sent, isEmpty);
    // A token lookup that throws is dropped too.
    final throwing = AppEvents(
      baseUrl: Uri.parse('https://example.test'),
      publishableKey: 'public',
      accessToken: () async => throw StateError('no keychain'),
      enabled: () => true,
      appVersion: 'v',
      os: 'windows',
      http: (_, _, _) async => (status: 204, body: null),
    );
    expect(await throwing.send('app_launch'), isFalse);
  });

  test('AC-046-28 app_launch is sent once per start', () async {
    final sent = <_Sent>[];
    final events = _events(sent)
      ..launch()
      ..launch();
    await Future<void>.delayed(Duration.zero);
    expect(sent.map((s) => s.body['event']), ['app_launch']);
    expect(events, isNotNull);
  });

  test(
    'AC-046-29 pro_feature_use says who pays: campaign, trial, paid, free',
    () {
      expect(
        appEventVia(
          const EffectiveLicence(
            state: LicenceState.trial,
            tier: Tier.pro,
            campaign: true,
          ),
        ),
        'campaign',
      );
      expect(
        appEventVia(
          const EffectiveLicence(state: LicenceState.trial, tier: Tier.trial),
        ),
        'trial',
      );
      expect(
        appEventVia(
          const EffectiveLicence(state: LicenceState.pro, tier: Tier.pro),
        ),
        'paid',
      );
      expect(
        appEventVia(
          const EffectiveLicence(state: LicenceState.team, tier: Tier.team),
        ),
        'paid',
      );
      expect(appEventVia(EffectiveLicence.free), 'free');
    },
  );

  test(
    'AC-046-30 a started Pro command reports the feature and who pays',
    () async {
      final sent = <_Sent>[];
      final events = _events(sent);
      const campaign = EffectiveLicence(
        state: LicenceState.trial,
        tier: Tier.pro,
        campaign: true,
      );
      events.jobStarted(
        _job(XcrossCommands.build(mode: BuildMode.release), JobStatus.running),
        campaign,
      );
      events.jobStarted(_job(['doctor'], JobStatus.running), campaign);
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(1));
      expect(sent.single.body['event'], 'pro_feature_use');
      expect(sent.single.body['props'], {
        'via': 'campaign',
        'feature': ProFeature.buildRun.name,
      });
    },
  );

  test(
    'AC-046-31 a finished job reports its workflow and a problem class only',
    () async {
      final sent = <_Sent>[];
      final events = _events(sent);
      events.jobFinished(
        _job(['flutter', 'build', '--release', '--ipa'], JobStatus.failed),
      );
      events.jobFinished(_job(['flutter', 'run'], JobStatus.succeeded));
      events.jobFinished(_job(['publish', 'a.ipa'], JobStatus.cancelled));
      events.jobFinished(
        _job(['flutter', 'run'], JobStatus.running),
      ); // not finished
      events.jobFinished(_job(['doctor'], JobStatus.failed)); // normal use
      await Future<void>.delayed(Duration.zero);
      final lines = [
        for (final s in sent) '${s.body['event']} ${s.body['props']}',
      ];
      expect(lines, [
        'workflow {workflow: build, outcome: failed}',
        'workflow {workflow: ipa, outcome: failed}',
        'app_error {errorClass: cli_failed}',
        'workflow {workflow: run, outcome: succeeded}',
        'workflow {workflow: release, outcome: cancelled}',
      ]);
      // No command, path or output ever travels.
      expect(
        jsonEncode([for (final s in sent) s.body]),
        isNot(contains('a.ipa')),
      );
    },
  );

  test('AC-046-32 problem classes follow the command, never its text', () {
    expect(
      appEventErrorClassOfCommand(['auth', 'api-key', '--key', 'x']),
      'signing_auth',
    );
    expect(appEventErrorClassOfCommand(['auth', 'status']), isNull);
    expect(appEventErrorClassOfCommand(['install', 'a.ipa']), 'device');
    expect(appEventErrorClassOfCommand(['setup']), 'toolchain');
    expect(appEventErrorClassOfCommand(['flutter', 'build']), 'cli_failed');
    expect(appEventErrorClassOfCommand(['devices', '--json']), isNull);
    for (final c in ['signing_auth', 'device', 'toolchain', 'cli_failed']) {
      expect(appEventErrorClasses, contains(c));
    }
  });
}
