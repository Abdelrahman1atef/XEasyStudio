import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/account/sign_in_gate.dart';
import 'package:xeasy_studio/src/licence/account_api.dart';
import 'package:xeasy_studio/src/licence/account_controller.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';

class _Api implements AccountApi {
  @override
  Future<AuthReply<void>> sendCode(String email) async => const AuthOk(null);
  @override
  Future<AuthReply<AuthSession>> verifyCode({
    required String email,
    required String code,
  }) async => const AuthRefused(AuthFailure.badCode);
  @override
  Future<AuthReply<AuthSession>> refresh(String r) async =>
      const AuthRefused(AuthFailure.signedOut);
  @override
  Future<AuthReply<LicenceResult>> licence({
    required String accessToken,
    required String machineId,
    String? name,
    String? os,
    bool move = false,
  }) async => throw UnimplementedError();
  @override
  Future<void> signOutMachine({
    required String accessToken,
    required String machineId,
  }) async {}
}

void main() {
  Widget host({bool withKey = true}) => MaterialApp(
    theme: xLightTheme(),
    home: SignInGate(
      account: AccountController(api: _Api(), store: MemoryKeyStore()),
      licence: withKey
          ? LicenceController(
              config: const LicenceConfig(),
              keyStore: MemoryKeyStore(),
            )
          : null,
    ),
  );

  testWidgets('a licence key is a second way in', (tester) async {
    await tester.pumpWidget(host());
    expect(find.text('Use a licence key'), findsOneWidget);
    await tester.tap(find.text('Use a licence key'));
    await tester.pump();
    expect(find.text('Activate'), findsOneWidget);
    expect(find.text('Sign in with email instead'), findsOneWidget);
  });

}
