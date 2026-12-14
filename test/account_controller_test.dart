import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/licence/account_api.dart';
import 'package:xeasy_studio/src/licence/account_controller.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';

class FakeApi implements AccountApi {
  AuthReply<void> sendReply = const AuthOk(null);
  AuthReply<AuthSession> verifyReply = AuthOk(_session('a1', 'r1'));
  AuthReply<AuthSession> refreshReply = AuthOk(_session('a2', 'r2'));
  AuthReply<LicenceResult> licenceReply = const AuthOk(
    LicenceResult(status: LicenceStatus.trialing, plan: 'trial'),
  );
  final sent = <String>[];
  final licenceTokens = <String>[];
  int refreshes = 0;
  int signOuts = 0;

  @override
  Future<AuthReply<void>> sendCode(String email) async {
    sent.add(email);
    return sendReply;
  }

  @override
  Future<AuthReply<AuthSession>> verifyCode({
    required String email,
    required String code,
  }) async => verifyReply;

  @override
  Future<AuthReply<AuthSession>> refresh(String refreshToken) async {
    refreshes++;
    return refreshReply;
  }

  @override
  Future<AuthReply<LicenceResult>> licence({
    required String accessToken,
    required String machineId,
    String? name,
    String? os,
    bool move = false,
  }) async {
    licenceTokens.add(accessToken);
    return licenceReply;
  }

  @override
  Future<void> signOutMachine({
    required String accessToken,
    required String machineId,
  }) async => signOuts++;
}

AuthSession _session(String access, String refresh) => AuthSession(
  accessToken: access,
  refreshToken: refresh,
  expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
  email: 'a@b.co',
);

void main() {
  late FakeApi api;
  late MemoryKeyStore store;
  late AccountController account;

  setUp(() {
    api = FakeApi();
    store = MemoryKeyStore();
    account = AccountController(api: api, store: store);
  });

  test('new user: email, code, signed in, session stored', () async {
    await account.sendCode(' A@B.co ');
    expect(api.sent, ['a@b.co']);
    expect(account.phase, AccountPhase.codeSent);
    expect(account.canResend, isFalse);
    await account.verify('123 456');
    expect(account.signedIn, isTrue);
    expect(await store.read(), contains('r1'));
  });

  test('bad email and bad digits never reach the service', () async {
    await account.sendCode('nope');
    expect(api.sent, isEmpty);
    expect(account.message!.text, AccountText.badEmail);
    await account.sendCode('a@b.co');
    await account.verify('12');
    expect(account.message!.text, AccountText.badDigits);
    expect(account.signedIn, isFalse);
  });

  test('wrong code keeps the code step', () async {
    await account.sendCode('a@b.co');
    api.verifyReply = const AuthRefused(AuthFailure.badCode);
    await account.verify('000000');
    expect(account.phase, AccountPhase.codeSent);
    expect(account.message!.text, AccountText.badCode);
  });

  test('returning user opens signed in from the stored session', () async {
    await store.write('{"refresh":"r1","email":"a@b.co"}');
    await account.load();
    expect(account.signedIn, isTrue);
    expect(account.email, 'a@b.co');
    // Offline: the licence check says unreachable, and nobody is signed out.
    api.refreshReply = const AuthUnreachable('no connection');
    final reply = await account.licence(machineId: 'm');
    expect(reply, isA<Unreachable<LicenceResult>>());
    expect(account.signedIn, isTrue);
  });

  test('licence check uses a fresh token and returns the plan', () async {
    await store.write('{"refresh":"r1","email":"a@b.co"}');
    await account.load();
    final reply = await account.licence(machineId: 'm');
    expect(api.refreshes, 1);
    expect(api.licenceTokens, ['a2']);
    expect(reply, isA<Answered<LicenceResult>>());
  });

  test('AC-039-6: a revoked session signs out with a clear message', () async {
    await store.write('{"refresh":"r1","email":"a@b.co"}');
    await account.load();
    api.refreshReply = const AuthRefused(AuthFailure.signedOut);
    await account.licence(machineId: 'm');
    expect(account.signedIn, isFalse);
    expect(account.message!.text, AccountText.signedOut);
    expect(await store.read(), isNull);
  });

  test('AC-039-6: a blocked account is told to write to support', () async {
    await store.write('{"refresh":"r1","email":"a@b.co"}');
    await account.load();
    api.refreshReply = const AuthRefused(AuthFailure.banned);
    await account.licence(machineId: 'm');
    expect(account.signedIn, isFalse);
    expect(account.message!.text, contains('xeasystudio@gmail.com'));
  });

  test('sign out frees the machine and forgets the session', () async {
    await account.sendCode('a@b.co');
    await account.verify('123456');
    await account.signOut(machineId: 'm');
    expect(api.signOuts, 1);
    expect(account.signedIn, isFalse);
    expect(await store.read(), isNull);
  });

  test('rate limit and outage get their own words', () async {
    api.sendReply = const AuthRefused(AuthFailure.rateLimited);
    await account.sendCode('a@b.co');
    expect(account.message!.text, AccountText.tooMany);
    api.sendReply = const AuthUnreachable('x');
    await account.sendCode('a@b.co');
    expect(account.message!.text, AccountText.unreachable);
    expect(account.phase, AccountPhase.signedOut);
  });

  test(
    'real-email end to end',
    () {},
    skip:
        'needs the owner to finish the '
        'Supabase Auth settings (SMTP and the email templates) and a real inbox',
  );
}
