import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/common/flutter_sdk_fix.dart';

void main() {
  test('Flutter versions with a compiler read newest first', () {
    expect(
      releaseVersionsText(['3.47.8', '3.50.1', '3.47.10']),
      '3.50.1, 3.47.10 and 3.47.8',
    );
    expect(releaseVersionsText(['3.47.8']), '3.47.8');
  });

  test('a long list says how many more', () {
    final many = [for (var i = 0; i < 10; i++) '3.47.$i'];
    expect(
      releaseVersionsText(many, shown: 3),
      '3.47.9, 3.47.8, 3.47.7 and 7 more',
    );
  });
}
