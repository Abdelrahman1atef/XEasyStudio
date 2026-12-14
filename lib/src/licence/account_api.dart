import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'licence_models.dart';
import 'licence_provider.dart';
// two Edge Functions Studio calls with the user's session. Everything here is
// the wire; the rules (when to refresh, what to show) live in AccountController.

/// Why the service refused, in terms the app acts on.
enum AuthFailure {
  /// The email is not an email address.
  invalidEmail,

  /// The code is wrong, used up, or older than 10 minutes.
  badCode,

  /// Too many requests (one code per minute, and a per-address cap).
  rateLimited,

  /// The owner blocked this account (spec 039).
  banned,

  /// The session is gone: the refresh token was revoked or already used, or
  /// the owner signed this account out everywhere (spec 039).
  signedOut,

  /// A function refused the access token (expired or not ours).
  unauthenticated,

  /// Anything else the service said.
  other,
}

/// The service's answer, a refusal with a reason, or no answer at all.
sealed class AuthReply<T> {
  const AuthReply();
}

final class AuthOk<T> extends AuthReply<T> {
  const AuthOk(this.value);
  final T value;
}

final class AuthRefused<T> extends AuthReply<T> {
  const AuthRefused(this.failure, [this.detail]);
  final AuthFailure failure;

  /// The service's own words, for the log; never shown as is.
  final String? detail;
}

/// No usable answer: no network, a timeout, a server error or a shape we do
/// not know. It never signs anyone out.
final class AuthUnreachable<T> extends AuthReply<T> {
  const AuthUnreachable(this.reason);
  final String reason;
}

/// A signed-in session. The access token lives in memory only; the refresh
/// token is what protected storage keeps.
class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.email,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String email;
}

/// The only way Studio reaches sign-in and the account licence.
abstract interface class AccountApi {
  /// Emails a 6-digit code to [email] (creating the account on first use).
  Future<AuthReply<void>> sendCode(String email);

  /// Trades the emailed code for a session.
  Future<AuthReply<AuthSession>> verifyCode({
    required String email,
    required String code,
  });

  /// Trades a refresh token for a fresh session.
  Future<AuthReply<AuthSession>> refresh(String refreshToken);

  /// The `licence` function: starts the trial at the first sign-in, registers
  /// this machine, returns the plan.
  Future<AuthReply<LicenceResult>> licence({
    required String accessToken,
    required String machineId,
    String? name,
    String? os,
    bool move = false,
  });

  /// The `signout` function: frees this machine's session slot (best effort).
  Future<void> signOutMachine({
    required String accessToken,
    required String machineId,
  });
}

/// Posts JSON with [headers] and returns the status and decoded body.
typedef AuthHttp = Future<({int status, Object? body})> Function(
  Uri url,
  Map<String, Object?> body,
  Map<String, String> headers,
);
/// No Apple data, no key material, nothing else is ever sent.
const accountRequestFields = {
  'email',
  'create_user',
  'type',
  'token',
  'refresh_token',
  'machineId',
  'name',
  'os',
  'move',
};

/// The only headers: the public key and the user's own session.
const accountRequestHeaders = {'apikey', 'authorization', 'content-type'};

class SupabaseAccountApi implements AccountApi {
  SupabaseAccountApi({
    required this.baseUrl,
    required this.publishableKey,
    AuthHttp? http,
    DateTime Function()? clock,
  }) : _http = http ?? ioAuthHttp,
       _clock = clock ?? DateTime.now;

  final Uri baseUrl;
  final String publishableKey;
  final AuthHttp _http;
  final DateTime Function() _clock;

  Uri _route(String path) {
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    final query = path.indexOf('?');
    return baseUrl.replace(
      path: '$base${query < 0 ? path : path.substring(0, query)}',
      query: query < 0 ? null : path.substring(query + 1),
    );
  }

  Future<({int status, Object? body})?> _post(
    String path,
    Map<String, Object?> body, {
    String? accessToken,
  }) async {
    assert(accountRequestFields.containsAll(body.keys));
    final headers = {
      'apikey': publishableKey,
      'content-type': 'application/json',
      if (accessToken != null) 'authorization': 'Bearer $accessToken',
    };
    assert(accountRequestHeaders.containsAll(headers.keys));
    try {
      return await _http(_route(path), body, headers);
    } on Object {
      return null;
    }
  }

  /// Maps a refusal to what the app acts on. Reads Supabase's `error_code`
  /// first, then the message, then the status.
  static AuthFailure failureOf(int status, Object? body) {
    final map = body is Map ? body : const {};
    final code = '${map['error_code'] ?? map['code'] ?? map['error'] ?? ''}'
        .toLowerCase();
    final text =
        '${map['msg'] ?? map['message'] ?? map['error_description'] ?? ''}'
            .toLowerCase();
    if (code == 'user_banned' || text.contains('banned')) {
      return AuthFailure.banned;
    }
    if (const {
          'refresh_token_not_found',
          'refresh_token_already_used',
          'session_not_found',
          'session_expired',
          'invalid_grant',
        }.contains(code) ||
        text.contains('invalid refresh token') ||
        text.contains('refresh token not found') ||
        text.contains('already used')) {
      return AuthFailure.signedOut;
    }
    if (status == 429 ||
        code.contains('rate_limit') ||
        text.contains('rate limit') ||
        text.contains('security purposes')) {
      return AuthFailure.rateLimited;
    }
    if (code == 'otp_expired' ||
        code == 'otp_disabled' ||
        text.contains('expired or is invalid') ||
        text.contains('token has expired') ||
        text.contains('invalid token') ||
        text.contains('otp')) {
      return AuthFailure.badCode;
    }
    if (code == 'email_address_invalid' ||
        code == 'validation_failed' ||
        text.contains('invalid email') ||
        text.contains('unable to validate email')) {
      return AuthFailure.invalidEmail;
    }
    return AuthFailure.other;
  }

  @override
  Future<AuthReply<void>> sendCode(String email) async {
    final reply = await _post('/auth/v1/otp', {
      'email': email,
      'create_user': true,
    });
    if (reply == null) return const AuthUnreachable('no connection');
    if (reply.status == 200) return const AuthOk(null);
    if (reply.status >= 500) return AuthUnreachable('HTTP ${reply.status}');
    return AuthRefused(
      failureOf(reply.status, reply.body),
      _detail(reply.body),
    );
  }

  /// A brand-new user's first code can arrive through the "Confirm sign up"
  /// template (Confirm email is on). Supabase's current docs verify an emailed
  /// code with type `email` for both, and list `signup` as the older name, so
  /// `email` goes first and `signup` is tried only when `email` says the code
  /// is not valid. A wrong code costs two quick calls, never more.
  static const verifyTypes = ['email', 'signup'];

  @override
  Future<AuthReply<AuthSession>> verifyCode({
    required String email,
    required String code,
  }) async {
    AuthReply<AuthSession> last = const AuthRefused(AuthFailure.badCode);
    for (final type in verifyTypes) {
      final reply = await _post('/auth/v1/verify', {
        'type': type,
        'email': email,
        'token': code,
      });
      if (reply == null) return const AuthUnreachable('no connection');
      if (reply.status == 200) {
        final session = _session(reply.body, fallbackEmail: email);
        return session == null
            ? const AuthUnreachable('unexpected answer')
            : AuthOk(session);
      }
      if (reply.status >= 500) return AuthUnreachable('HTTP ${reply.status}');
      final failure = failureOf(reply.status, reply.body);
      last = AuthRefused(failure, _detail(reply.body));
      // Only a bad code tries the next type.
      if (failure != AuthFailure.badCode) return last;
    }
    return last;
  }

  @override
  Future<AuthReply<AuthSession>> refresh(String refreshToken) async {
    final reply = await _post('/auth/v1/token?grant_type=refresh_token', {
      'refresh_token': refreshToken,
    });
    if (reply == null) return const AuthUnreachable('no connection');
    if (reply.status == 200) {
      final session = _session(reply.body);
      return session == null
          ? const AuthUnreachable('unexpected answer')
          : AuthOk(session);
    }
    if (reply.status >= 500) return AuthUnreachable('HTTP ${reply.status}');
    var failure = failureOf(reply.status, reply.body);
    // Any 4xx on a refresh means this token is no good any more.
    if (failure == AuthFailure.other || failure == AuthFailure.badCode) {
      failure = AuthFailure.signedOut;
    }
    return AuthRefused(failure, _detail(reply.body));
  }

  @override
  Future<AuthReply<LicenceResult>> licence({
    required String accessToken,
    required String machineId,
    String? name,
    String? os,
    bool move = false,
  }) async {
    final reply = await _post('/functions/v1/licence', {
      'machineId': machineId,
      if (name != null && name.isNotEmpty) 'name': name,
      if (os != null && os.isNotEmpty) 'os': os,
      if (move) 'move': true,
    }, accessToken: accessToken);
    if (reply == null) return const AuthUnreachable('no connection');
    if (reply.status == 401 || reply.status == 403) {
      return const AuthRefused(AuthFailure.unauthenticated);
    }
    if (reply.status != 200) return AuthUnreachable('HTTP ${reply.status}');
    final result = parseAccountLicence(reply.body);
    return result == null
        ? const AuthUnreachable('unexpected answer')
        : AuthOk(result);
  }

  @override
  Future<void> signOutMachine({
    required String accessToken,
    required String machineId,
  }) async {
    await _post('/functions/v1/signout', {
      'machineId': machineId,
    }, accessToken: accessToken);
  }

  AuthSession? _session(Object? body, {String? fallbackEmail}) {
    if (body is! Map) return null;
    final access = body['access_token'];
    final refresh = body['refresh_token'];
    if (access is! String || access.isEmpty) return null;
    if (refresh is! String || refresh.isEmpty) return null;
    final user = body['user'];
    final email = user is Map && user['email'] is String
        ? user['email'] as String
        : fallbackEmail;
    if (email == null || email.isEmpty) return null;
    final seconds = body['expires_in'] is num
        ? (body['expires_in'] as num).toInt()
        : 3600;
    return AuthSession(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: _clock().toUtc().add(Duration(seconds: seconds)),
      email: email.toLowerCase(),
    );
  }

  static String? _detail(Object? body) => body is Map
      ? '${body['error_code'] ?? body['code'] ?? ''} ${body['msg'] ?? body['message'] ?? ''}'
            .trim()
      : null;

  /// The `licence` function answers like key validation, plus `none` when the
  /// account has no licence and its trial was already used.
  static LicenceResult? parseAccountLicence(Object? body) {
    if (body is Map && body['status'] == 'none') {
      return LicenceResult(
        status: LicenceStatus.expired,
        plan: 'trial',
        campaign: CampaignSnapshot.fromServer(body['campaign']),
      );
    }
    return LocalLicenceProvider.parseValidate(body);
  }
}

/// [AuthHttp] over `dart:io`: short timeouts, no redirects, JSON both ways.
Future<({int status, Object? body})> ioAuthHttp(
  Uri url,
  Map<String, Object?> body,
  Map<String, String> headers,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.postUrl(url);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    // UTF-8 bytes, not write(): without a charset dart:io encodes as
    // Latin-1 and throws on "â€¦", "âœ”" or Arabic text, so error reports with
    // such characters were never sent (2026-11-12).
    final bytes = utf8.encode(jsonEncode(body));
    request.headers.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(const Duration(seconds: 20));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
    Object? decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
    return (status: response.statusCode, body: decoded);
  } finally {
    client.close(force: true);
  }
}
