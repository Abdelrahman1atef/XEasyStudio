// Swift package; the fix names the plugin with the older pin.
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/common/pin_conflict_fix.dart';

void main() {
  test('read from SwiftPM\'s own message (engines before the coded error)', () {
    final problem = PinConflictProblem.fromText(
      "error: Dependencies could not be resolved because 'firebase_messaging' "
      "depends on 'firebase-ios-sdk' 13.0.0 and 'firebase_remote_config' "
      "depends on 'firebase-ios-sdk' 13.1.1.",
    )!;
    expect(problem.upgrade, ['firebase_messaging']);
    expect(problem.package, 'firebase-ios-sdk');
    expect(problem.pubArguments, ['pub', 'upgrade', 'firebase_messaging']);
  });

  test('the older pin is upgraded whichever plugin is named first', () {
    final problem = PinConflictProblem.fromText(
      "because 'a_plugin' depends on 'pkg' 2.10.0 and 'b_plugin' depends on "
      "'pkg' 2.9.1.",
    )!;
    expect(problem.upgrade, ['b_plugin']);
  });

  test('read from the engine\'s coded error and its hint', () {
    final problem = PinConflictProblem.fromText(
      'error: [build.plugin_pin_conflict] firebase_messaging 17.0.0 pins '
      'firebase-ios-sdk 13.0.0; firebase_core 5.1.0 pins 13.1.1. Run '
      '"flutter pub upgrade firebase_messaging" so they agree.',
    )!;
    expect(problem.upgrade, ['firebase_messaging']);
    expect(problem.message, startsWith('firebase_messaging 17.0.0 pins'));
  });

  test('other resolution errors are not this problem', () {
    expect(
      PinConflictProblem.fromText(
        "error: Dependencies could not be resolved because no versions of "
        "'abc' match the requirement 1.0.0..<2.0.0.",
      ),
      isNull,
    );
    expect(
      PinConflictProblem.fromText(
        "because 'a' depends on 'x' 1.0.0 and 'b' depends on 'y' 2.0.0.",
      ),
      isNull,
      reason: 'two different packages',
    );
  });
}
