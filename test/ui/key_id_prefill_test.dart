import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/signing/team_key.dart';

import 'app_test.dart' show pumpStudio, go, settle;

Future<void> _enter(WidgetTester tester, String label, String text) async {
  final field = find.widgetWithText(TextField, label);
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  // The file field commits on submit (like pressing Enter after pasting a path).
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await settle(tester, 2);
}

String _keyIdText(WidgetTester tester) => tester
    .widget<TextField>(find.widgetWithText(TextField, 'Key ID'))
    .controller!
    .text;

void main() {
  test('keyIdFromP8Path reads Apple\'s file name and nothing else', () {
    expect(keyIdFromP8Path(r'C:\keys\AuthKey_ABC123DEF4.p8'), 'ABC123DEF4');
    expect(
      keyIdFromP8Path('/home/me/Downloads/AuthKey_ABC123DEF4.p8'),
      'ABC123DEF4',
    );
    expect(keyIdFromP8Path('AuthKey_abc123.P8'), 'ABC123', reason: 'any case');
    expect(keyIdFromP8Path(r'C:\keys\key.p8'), isNull);
    expect(keyIdFromP8Path(r'C:\keys\AuthKey_.p8'), isNull);
    expect(keyIdFromP8Path(r'C:\keys\AuthKey_ABC123.p8.bak'), isNull);
    expect(
      keyIdFromP8Path(r'C:\AuthKey_ABC\x\key.p8'),
      isNull,
      reason: 'only the file name counts',
    );
    expect(keyIdFromP8Path(null), isNull);
  });

  testWidgets('choosing AuthKey_<KeyID>.p8 fills the Key ID and says so', (
    tester,
  ) async {
    await pumpStudio(tester, size: const Size(1500, 2400));
    await go(tester, 'Signing');
    expect(_keyIdText(tester), isEmpty);
    await _enter(tester, 'Private key (.p8)', r'C:\keys\AuthKey_ABC123DEF4.p8');
    expect(_keyIdText(tester), 'ABC123DEF4');
    expect(find.byKey(const ValueKey('key-id-from-file')), findsOneWidget);
    expect(
      find.textContaining('Check it matches App Store Connect'),
      findsOneWidget,
    );
  });

  testWidgets('a Key ID the user typed is kept; a renamed file fills nothing', (
    tester,
  ) async {
    await pumpStudio(tester, size: const Size(1500, 2400));
    await go(tester, 'Signing');
    await _enter(tester, 'Key ID', 'MYKEY');
    await _enter(tester, 'Private key (.p8)', r'C:\keys\AuthKey_ABC123DEF4.p8');
    expect(_keyIdText(tester), 'MYKEY');
    expect(find.byKey(const ValueKey('key-id-from-file')), findsNothing);
    await _enter(tester, 'Key ID', '');
    await _enter(tester, 'Private key (.p8)', r'C:\keys\renamed.p8');
    expect(_keyIdText(tester), isEmpty);
    expect(find.byKey(const ValueKey('key-id-from-file')), findsNothing);
  });
}
