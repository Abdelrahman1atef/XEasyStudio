import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../cli/secret_redactor.dart';
import '../product.dart';
import 'account_api.dart';
import 'key_store.dart';
import 'licence_models.dart';
import 'licence_provider.dart';
import 'machine_identity.dart';
// refresh token lives in OS protected storage (its own entry, not the licence
// key's); the access token lives in memory only. Both are masked in logs.

/// What the licence check needs from the account, without knowing tokens.
abstract interface class AccountLicenceSource {
  /// A session exists (it may be offline right now).
  bool get signedIn;

  /// The account's licence: starts the trial at the first sign-in and
  /// registers this machine. Never signs anyone out by itself on a network
  /// failure.
  Future<ProviderReply<LicenceResult>> licence({
    required String machineId,
    bool move = false,
  });

  /// Frees this machine's session slot (best effort).
  Future<void> releaseMachine({required String machineId});

  /// The signed-in address, for the account card.
  String? get email;

  /// Signs out here: frees the slot and forgets the session.
  Future<void> signOut({required String machineId});
}

enum AccountPhase {
  /// Nobody is signed in: the email step.
  signedOut,

  /// A code was emailed: the code step.
  codeSent,

  /// A request is running.
  working,

  /// A session exists.
  signedIn,
}

/// A line for the sign-in screen and the account card.
class AccountMessage {
  const AccountMessage(this.text, {this.error = false});
  final String text;
  final bool error;
}

/// The words the screens show. English here; the Arabic strings arrive with
/// the localisation layer (queue item 8).
abstract final class AccountText {
  static const badEmail = 'Enter a valid email address.';
  static const badDigits = 'Enter the 6 digits from the email.';
  static const badCode =
      'That code is wrong or has expired. Check it, or press Resend.';
  static const tooMany = 'Too many tries. Wait a minute and try again.';
  static const unreachable =
      'Could not reach the sign-in service. Check your connection and try '
      'again.';
  static const signedOut = 'You were signed out. Sign in again.';
  static const banned =
      'This account is blocked. Write to $supportEmail and we will look into '
      'it.';
  static const generic = 'Something went wrong. Try again in a moment.';
  static String codeSent(String email) =>
      'We sent a 6-digit code to $email. It expires in 10 minutes.';
}

class AccountController extends ChangeNotifier implements AccountLicenceSource {
  AccountController({
    required this.api,
    required this.store,
    DateTime Function()? clock,
    this.resendAfter = const Duration(seconds: 60),
    this.refreshMargin = const Duration(seconds: 60),
  }) : _clock = clock ?? DateTime.now;

  final AccountApi api;

  /// Holds `{"refresh": "...", "email": "..."}` as one protected string.
  final LicenceKeyStore store;
  final DateTime Function() _clock;

  /// The wait before another code may be sent.
  final Duration resendAfter;

  /// Refresh the access token when it ends within this long.
  final Duration refreshMargin;

  AccountPhase _phase = AccountPhase.signedOut;
  AccountMessage? _message;
  String? _email;
  String? _accessToken;
  String? _refreshToken;
  DateTime? _accessExpires;
  DateTime? _resendAt;
  Completer<String?>? _refreshing;

  AccountPhase get phase => _phase;
  AccountMessage? get message => _message;

  /// The address being signed in, or the signed-in one.
  @override
  String? get email => _email;

  @override
  bool get signedIn => _phase == AccountPhase.signedIn;

  bool get busy => _phase == AccountPhase.working;

  /// "Resend" is available again (60 seconds after the last code).
  bool get canResend {
    final at = _resendAt;
    return _phase == AccountPhase.codeSent &&
        (at == null || !_clock().isBefore(at));
  }

  /// Seconds until "Resend" works, for the button's label.
  int get resendWaitSeconds {
    final at = _resendAt;
    if (at == null) return 0;
    final left = at.difference(_clock());
    return left.isNegative ? 0 : (left.inMilliseconds / 1000).ceil();
  }

  void _say(String text, {bool error = false}) =>
      _message = AccountMessage(text, error: error);

  // ----- Start-up -----------------------------------------------------------

  /// Reads the stored session. Never waits for the network: a stored session
  /// means signed in at once (the app opens offline); the first licence check
  /// refreshes it, and a revoked or blocked session signs out then.
  Future<void> load() async {
    final raw = await store.read();
    if (raw != null) {
      try {
        final json = jsonDecode(raw);
        if (json is Map &&
            json['refresh'] is String &&
            json['email'] is String) {
          _refreshToken = json['refresh'] as String;
          _email = json['email'] as String;
          SecretRedactor.registerProcessSecret(_refreshToken!);
          _phase = AccountPhase.signedIn;
        }
      } on FormatException {
        await store.delete(); // unreadable: start clean
      }
    }
    notifyListeners();
  }

  // ----- The email â†’ code â†’ session steps -----------------------------------

  Future<void> sendCode(String address) async {
    if (busy) return;
    final email = address.trim().toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      _say(AccountText.badEmail, error: true);
      notifyListeners();
      return;
    }
    final before = _phase;
    _phase = AccountPhase.working;
    _email = email;
    _message = null;
    notifyListeners();
    final reply = await api.sendCode(email);
    switch (reply) {
      case AuthOk():
        _phase = AccountPhase.codeSent;
        _resendAt = _clock().add(resendAfter);
        _say(AccountText.codeSent(email));
      case AuthRefused(:final failure):
        _phase = before == AccountPhase.codeSent
            ? AccountPhase.codeSent
            : AccountPhase.signedOut;
        _say(_wordsFor(failure), error: true);
      case AuthUnreachable():
        _phase = before == AccountPhase.codeSent
            ? AccountPhase.codeSent
            : AccountPhase.signedOut;
        _say(AccountText.unreachable, error: true);
    }
    notifyListeners();
  }

  /// Sends another code to the same address (after [resendAfter]).
  Future<void> resend() async {
    final email = _email;
    if (email == null || !canResend) return;
    await sendCode(email);
  }

  /// Back to the email step (a wrong address, or "use another email").
  void useAnotherEmail() {
    if (busy) return;
    _phase = AccountPhase.signedOut;
    _message = null;
    _resendAt = null;
    notifyListeners();
  }

  Future<void> verify(String code) async {
    final email = _email;
    if (busy || email == null || _phase != AccountPhase.codeSent) return;
    final digits = code.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(digits)) {
      _say(AccountText.badDigits, error: true);
      notifyListeners();
      return;
    }
    _phase = AccountPhase.working;
    _message = null;
    notifyListeners();
    final reply = await api.verifyCode(email: email, code: digits);
    switch (reply) {
      case AuthOk(:final value):
        await _adopt(value);
      case AuthRefused(:final failure):
        _phase = AccountPhase.codeSent;
        _say(_wordsFor(failure), error: true);
      case AuthUnreachable():
        _phase = AccountPhase.codeSent;
        _say(AccountText.unreachable, error: true);
    }
    notifyListeners();
  }

  Future<void> _adopt(AuthSession session) async {
    final old = _refreshToken;
    if (old != null && old != session.refreshToken) {
      SecretRedactor.unregisterProcessSecret(old);
    }
    _accessToken = session.accessToken;
    _refreshToken = session.refreshToken;
    _accessExpires = session.expiresAt;
    _email = session.email;
    SecretRedactor.registerProcessSecret(session.accessToken);
    SecretRedactor.registerProcessSecret(session.refreshToken);
    await store.write(
      jsonEncode({'refresh': session.refreshToken, 'email': session.email}),
    );
    _phase = AccountPhase.signedIn;
    _message = null;
  }

  // ----- Keeping the session alive ------------------------------------------

  /// A valid access token, refreshing it when it ends soon. Null while the
  /// service cannot be reached (offline) or when the session is gone (the
  /// account then signs out with a message).
  Future<String?> accessToken() async {
    final token = _accessToken;
    final expires = _accessExpires;
    if (token != null &&
        expires != null &&
        expires.isAfter(_clock().add(refreshMargin))) {
      return token;
    }
    return _refresh();
  }

  Future<String?> _refresh() {
    final running = _refreshing;
    if (running != null) return running.future; // one refresh at a time
    final done = Completer<String?>();
    _refreshing = done;
    () async {
      try {
        final refresh = _refreshToken;
        if (refresh == null) return done.complete(null);
        final reply = await api.refresh(refresh);
        switch (reply) {
          case AuthOk(:final value):
            await _adopt(value);
            notifyListeners();
            done.complete(value.accessToken);
          case AuthUnreachable():
            done.complete(null); // offline: stay signed in
          case AuthRefused(:final failure):
            await _endSession(failure);
            done.complete(null);
        }
      } on Object {
        if (!done.isCompleted) done.complete(null);
      } finally {
        _refreshing = null;
      }
    }();
    return done.future;
  }

  /// The service ended this session (revoked, or the account is blocked): clear
  /// it and say why, in plain words.
  Future<void> _endSession(AuthFailure failure) async {
    final refresh = _refreshToken;
    if (refresh != null) SecretRedactor.unregisterProcessSecret(refresh);
    final access = _accessToken;
    if (access != null) SecretRedactor.unregisterProcessSecret(access);
    _accessToken = null;
    _refreshToken = null;
    _accessExpires = null;
    await store.delete();
    _phase = AccountPhase.signedOut;
    _say(
      failure == AuthFailure.banned
          ? AccountText.banned
          : AccountText.signedOut,
      error: true,
    );
    notifyListeners();
  }

  // ----- The account's licence ----------------------------------------------

  @override
  Future<ProviderReply<LicenceResult>> licence({
    required String machineId,
    bool move = false,
  }) async {
    final pc = pcInfo();
    var token = await accessToken();
    if (!signedIn) return const Unreachable('signed out');
    if (token == null) return const Unreachable('offline');
    var reply = await api.licence(
      accessToken: token,
      machineId: machineId,
      name: pc.name,
      os: pc.os,
      move: move,
    );
    if (reply is AuthRefused<LicenceResult> &&
        reply.failure == AuthFailure.unauthenticated) {
      // The access token was refused: one refresh, one more try.
      _accessExpires = null;
      token = await accessToken();
      if (!signedIn) return const Unreachable('signed out');
      if (token == null) return const Unreachable('offline');
      reply = await api.licence(
        accessToken: token,
        machineId: machineId,
        name: pc.name,
        os: pc.os,
        move: move,
      );
      if (reply is AuthRefused<LicenceResult>) {
        await _endSession(AuthFailure.signedOut);
        return const Unreachable('signed out');
      }
    }
    return switch (reply) {
      AuthOk(:final value) => Answered(value),
      AuthRefused(:final failure) => Unreachable('refused: ${failure.name}'),
      AuthUnreachable(:final reason) => Unreachable(reason),
    };
  }

  @override
  Future<void> releaseMachine({required String machineId}) async {
    final token = _accessToken;
    if (token == null) return;
    try {
      await api.signOutMachine(accessToken: token, machineId: machineId);
    } on Object {
      // Best effort: the slot is freed by support or the next sign-in.
    }
  }

  /// Signs out here: frees this machine's slot, forgets the session, goes back
  /// to the email step.
  @override
  Future<void> signOut({required String machineId}) async {
    await releaseMachine(machineId: machineId);
    await _endQuietly();
    notifyListeners();
  }

  Future<void> _endQuietly() async {
    final refresh = _refreshToken;
    if (refresh != null) SecretRedactor.unregisterProcessSecret(refresh);
    final access = _accessToken;
    if (access != null) SecretRedactor.unregisterProcessSecret(access);
    _accessToken = null;
    _refreshToken = null;
    _accessExpires = null;
    _email = null;
    _resendAt = null;
    await store.delete();
    _phase = AccountPhase.signedOut;
    _message = null;
  }

  String _wordsFor(AuthFailure failure) => switch (failure) {
    AuthFailure.invalidEmail => AccountText.badEmail,
    AuthFailure.badCode => AccountText.badCode,
    AuthFailure.rateLimited => AccountText.tooMany,
    AuthFailure.banned => AccountText.banned,
    AuthFailure.signedOut => AccountText.signedOut,
    _ => AccountText.generic,
  };
}
