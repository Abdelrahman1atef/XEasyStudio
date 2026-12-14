import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/usage/usage_tracker.dart';

void main() {
  test('maps only build, run, IPA and release commands', () {
    expect(UsageTracker.actionsFor(['flutter', 'build', '--release', '--ipa']), ['build', 'ipa']);
    expect(UsageTracker.actionsFor(['flutter', 'run', '--debug']), ['run']);
    expect(UsageTracker.actionsFor(['publish', 'private.ipa']), ['release']);
    expect(UsageTracker.actionsFor(['auth', 'api-key', '--key', 'secret']), isEmpty);
  });

  test('sends only allowlisted fields after sign-in', () async {
    final sent = <Map<String, Object?>>[];
    final tracker = UsageTracker(
      baseUrl: Uri.parse('https://example.test'),
      publishableKey: 'public',
      accessToken: () async => 'session',
      hasSigningAccount: () => true,
      http: (url, body, headers) async {
        expect(url.path, '/functions/v1/usage');
        expect(headers['authorization'], 'Bearer session');
        sent.add(body);
        return (status: 200, body: null);
      },
    );
    await tracker.send('ipa', 'started');
    await tracker.send('auth', 'started');
    expect(sent, [{ 'action': 'ipa', 'phase': 'started', 'hasSigningAccount': true }]);
  });
}
