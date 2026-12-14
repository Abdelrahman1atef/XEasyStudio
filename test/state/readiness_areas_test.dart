import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/cli/xcross_commands.dart';
import 'package:xeasy_studio/src/cli/xcross_events.dart';
import 'package:xeasy_studio/src/state/job.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import '../support/fake_launcher.dart';

import 'package:xeasy_studio/src/state/readiness.dart';

DoctorCheckResult _check(String name, String status, String message) =>
    DoctorCheckResult(
      section: 'iOS toolchain',
      name: name,
      status: status,
      message: message,
    );

void main() {
  test('a missing Xcode SDK is the Xcode SDK row\'s problem, not LLVM\'s', () {
    const sdkMissing = 'Bad state: Darwin SDK is not installed.';
    expect(
      ReadinessController.areaOf(_check('iOS clang', 'failure', sdkMissing)),
      ReadinessArea.darwinSdk,
    );
    expect(
      ReadinessController.areaOf(_check('iOS linker', 'failure', sdkMissing)),
      ReadinessArea.darwinSdk,
    );
    // A genuine LLVM problem stays LLVM's.
    expect(
      ReadinessController.areaOf(
        _check('iOS clang', 'failure', 'clang++ not found'),
      ),
      ReadinessArea.llvm,
    );
    expect(
      ReadinessController.areaOf(
        _check('iOS linker', 'warning', 'selector stub defect'),
      ),
      ReadinessArea.llvm,
    );
  });

  test('"App Store signing" belongs to the sign-in area', () {
    expect(
      ReadinessController.areaOf(
        _check('App Store signing', 'warning', 'individual key'),
      ),
      ReadinessArea.auth,
    );
  });

  group(
    'Signing falls back to the saved sign-in when the doctor has no auth check',
    () {
      ReadinessController controller() => ReadinessController(
        JobCenter(
          launcher: FakeLauncher(),
          invocation: () => const XcrossInvocation.binary(),
        ),
        Settings(),
      );

      test('nothing known: unknown, as before', () {
        expect(controller().signing.health, Health.unknown);
      });

      test(
        'a saved team key with its file is ready; an individual key warns',
        () {
          final ready = controller()
            ..savedSignIn = const AuthStatusReport(
              apiKey: SavedApiKey(
                keyType: 'team',
                keyId: 'AB12',
                privateKeyFound: true,
              ),
            );
          expect(ready.signing.health, Health.ok);
          expect(ready.signing.message, contains('AB12'));
          final individual = controller()
            ..savedSignIn = const AuthStatusReport(
              apiKey: SavedApiKey(
                keyType: 'individual',
                keyId: 'AB12',
                privateKeyFound: true,
              ),
            );
          expect(individual.signing.health, Health.warning);
        },
      );

      test('a missing .p8 or a key problem is failed', () {
        final gone = controller()
          ..savedSignIn = const AuthStatusReport(
            apiKey: SavedApiKey(
              keyType: 'team',
              keyId: 'AB12',
              privateKeyPath: r'C:\k\AuthKey_AB12.p8',
            ),
          );
        expect(gone.signing.health, Health.failed);
        final bad = controller()
          ..savedSignIn = const AuthStatusReport(
            apiKey: SavedApiKey(
              keyType: 'team',
              privateKeyFound: true,
              problem: 'HTTP 401',
            ),
          );
        expect(bad.signing.health, Health.failed);
        expect(bad.signing.message, contains('HTTP 401'));
      });
    },
  );
}
