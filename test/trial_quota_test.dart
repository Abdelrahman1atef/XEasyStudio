import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/licence/trial_quota.dart';
import 'package:xeasy_studio/src/state/job.dart';

import 'support/fake_launcher.dart';

void main() {
  test('classifies metered commands without paths or arguments', () {
    expect(TrialQuota.actionFor(['flutter', 'build', '--ipa']), 'build_ipa');
    expect(TrialQuota.actionFor(['flutter', 'run', '--debug']), 'run');
    expect(TrialQuota.actionFor(['release', 'check', '--json']), isNull);
    expect(TrialQuota.actionFor(['publish', 'private.ipa']), 'release');
    expect(TrialQuota.actionFor(['auth', 'status', '--json']), isNull);
  });

  test('a denied reservation never launches the engine', () async {
    var starts = 0;
    final launcher = FakeLauncher(
      onStart: (_, _) async {
        starts++;
      },
    );
    final job = Job(
      title: 'Build',
      command: const ['flutter', 'build', '--ipa'],
      invocation: const XcrossInvocation.binary(),
      launcher: launcher,
      authorize: (_) async => 'Trial allowance is used.',
    );
    await job.start();
    expect(starts, 0);
    expect(job.authorizationDenied, true);
    expect(job.status, JobStatus.failed);
  });
}
