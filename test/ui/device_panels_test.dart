// The iPhone parts of Build & Run on their own, with nothing else redrawing
// the page: a button that shows a running job must hear the job end.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/app/services.dart';
import 'package:xeasy_studio/design_system/design_system.dart';
import 'package:xeasy_studio/features/devices/device_panels.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';
import 'package:xeasy_studio/src/host/host_platform.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/log_session.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';
import 'app_test.dart' show settle;

final _teamKey = AuthStatusReport.fromJson(
  jsonDecode(
    jsonEncode({
      'v': 1,
      'type': 'auth_status',
      'deviceBuilds': 'api-key',
      'appStoreBuilds': 'api-key',
      'appleId': null,
      'apiKey': {
        'keyType': 'team',
        'issuerId': 'issuer-uuid',
        'keyId': 'KEY123',
        'privateKeyPath': r'C:\keys\AuthKey_KEY123.p8',
        'privateKeyFound': true,
      },
    }),
  ) as Map<String, Object?>,
);

void main() {
  testWidgets('Sign & install stops showing "Installing…" when the install '
      'ends', (tester) async {
    final finish = Completer<void>();
    final launcher = FakeLauncher(
      onStart: (process, arguments) async {
        if (arguments.first == 'install') await finish.future;
        await process.exit(0);
      },
    );
    final settings = Settings()..lastIpa = r'C:\builds\demo.ipa';
    final jobs = JobCenter(
      launcher: launcher,
      invocation: () => const XcrossInvocation.binary(),
    );
    final services = StudioServices(
      host: HostPlatform.current(),
      launcher: launcher,
      settings: settings,
      jobs: jobs,
      logs: LogSession(jobs, notifyEvery: Duration.zero),
    )..readiness.savedSignIn = _teamKey;
    await tester.pumpWidget(
      Services(
        services: services,
        child: MaterialApp(
          theme: xDarkTheme(),
          home: const Scaffold(
            body: SingleChildScrollView(child: InstallIpaCard()),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Sign & install'));
    await settle(tester, 2);
    expect(find.text('Installing…'), findsOneWidget);

    finish.complete();
    await settle(tester, 4);
    expect(find.text('Installing…'), findsNothing);
    expect(find.text('Sign & install'), findsOneWidget);
  });
}
