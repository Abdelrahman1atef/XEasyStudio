import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'licence_models.dart';

/// A provider's reply, or the fact that it could not be asked.
sealed class ProviderReply<T> {
  const ProviderReply();
}

final class Answered<T> extends ProviderReply<T> {
  const Answered(this.value);
  final T value;
}

/// No usable answer: no network, a timeout, an error status or an unexpected
/// shape. It never lapses a key (spec 034 edge cases).
final class Unreachable<T> extends ProviderReply<T> {
  const Unreachable(this.reason);
  final String reason;
}

/// The trial service's answer to "start a trial for this email".
class TrialReply {
  const TrialReply({required this.started, this.reason});

  /// A key was emailed.
  final bool started;

  /// Why not, in the service's words (shown redacted).
  final String? reason;
}
abstract interface class LicenceProvider {
  String get id;

  /// Registers [machineId] for [key] and returns the key's state.
  Future<ProviderReply<LicenceResult>> activate({
    required String key,
    required String machineId,
  });

  Future<ProviderReply<LicenceResult>> validate({
    required String key,
    required String machineId,
  });

  /// Frees [machineId]'s slot. `true` once the slot is free.
  Future<ProviderReply<bool>> deactivate({
    required String key,
    required String machineId,
  });
  Future<ProviderReply<TrialReply>> startTrial({
    required String email,
    required String machineId,
  });
}

/// Posts JSON and returns the HTTP status and decoded body.
typedef LicenceHttp = Future<({int status, Object? body})> Function(
  Uri url,
  Map<String, String> fields,
);
const licenceRequestFields = {'key', 'machineId', 'email'};

/// Our own licence service (addendum E06, PocketBase routes).
class LocalLicenceProvider implements LicenceProvider {
  LocalLicenceProvider(this.baseUrl, {LicenceHttp? http})
    : _http = http ?? ioLicenceHttp;

  final Uri baseUrl;
  final LicenceHttp _http;

  @override
  String get id => 'local';

  Uri _route(String path) => baseUrl.replace(
    path:
        '${baseUrl.path.endsWith('/') ? baseUrl.path.substring(0, baseUrl.path.length - 1) : baseUrl.path}$path',
  );

  Future<({int status, Object? body})?> _post(
    String path,
    Map<String, String> fields,
  ) async {
    assert(licenceRequestFields.containsAll(fields.keys));
    try {
      return await _http(_route(path), fields);
    } on Object {
      return null;
    }
  }

  @override
  Future<ProviderReply<LicenceResult>> activate({
    required String key,
    required String machineId,
  }) => validate(key: key, machineId: machineId);

  @override
  Future<ProviderReply<LicenceResult>> validate({
    required String key,
    required String machineId,
  }) async {
    final reply = await _post('/api/licence/validate', {
      'key': key,
      'machineId': machineId,
    });
    if (reply == null) return const Unreachable('no connection');
    if (reply.status != 200) return Unreachable('HTTP ${reply.status}');
    final result = parseValidate(reply.body);
    return result == null
        ? const Unreachable('unexpected answer')
        : Answered(result);
  }

  /// Maps the service's validate answer (plan decision 3).
  static LicenceResult? parseValidate(Object? body) {
    if (body is! Map) return null;
    DateTime? millis(Object? v) => v is num
        ? DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true)
        : null;
    int? whole(Object? v) => v is num ? v.toInt() : null;
    final plan = body['plan'] is String ? body['plan'] as String : null;
    final status = switch (body['status']) {
      'trial' => LicenceStatus.trialing,
      'active' => LicenceStatus.activeNotRenewing,
      'expired' => LicenceStatus.expired,
      'revoked' => LicenceStatus.revoked,
      'suspended' => LicenceStatus.suspended,
      'invalid' => LicenceStatus.invalid,
      'too_many_machines' || 'move_not_allowed' => LicenceStatus.limitReached,
      _ => null,
    };
    if (status == null) return null;
    final endsAt = millis(body['expiresAt']);
    // An entitling answer without an end date is not one we understand.
    if (status.entitles && endsAt == null) return null;
    return LicenceResult(
      status: status,
      plan: plan,
      endsAt: endsAt,
      paidMonths: whole(body['paidMonths']),
      activationsAllowed: whole(body['max'] ?? body['maxMachines']),
      pcName: _thisPcName(body['machines']),
      campaign: CampaignSnapshot.fromServer(body['campaign']),
      offer:
          status == LicenceStatus.limitReached &&
              (body.containsKey('inUse') || body.containsKey('canMove'))
          ? _offer(body)
          : null,
    );
  }

  static LicencePc _pc(Object? raw) {
    final m = raw is Map ? raw : const {};
    final seen = m['lastSeen'];
    return LicencePc(
      name: m['name'] is String ? m['name'] as String : null,
      os: m['os'] is String ? m['os'] as String : null,
      lastSeen: seen is num
          ? DateTime.fromMillisecondsSinceEpoch(seen.toInt(), isUtc: true)
          : null,
      thisPc: m['thisPc'] == true,
    );
  }

  static String? _thisPcName(Object? machines) {
    if (machines is! List) return null;
    for (final raw in machines) {
      final pc = _pc(raw);
      if (pc.thisPc && (pc.name ?? '').isNotEmpty) return pc.name;
    }
    return null;
  }

  static MoveOffer _offer(Map body) {
    final at = body['moveAvailableAt'];
    final list = body['inUse'];
    return MoveOffer(
      inUse: [
        if (list is List)
          for (final raw in list) _pc(raw),
      ],
      canMove: body['canMove'] == true && body['status'] != 'move_not_allowed',
      moveAvailableAt: at is num
          ? DateTime.fromMillisecondsSinceEpoch(at.toInt(), isUtc: true)
          : null,
    );
  }

  @override
  Future<ProviderReply<bool>> deactivate({
    required String key,
    required String machineId,
  }) async {
    final reply = await _post('/api/licence/deactivate', {
      'key': key,
      'machineId': machineId,
    });
    if (reply == null) return const Unreachable('no connection');
    if (reply.status != 200 || reply.body is! Map) {
      return Unreachable('HTTP ${reply.status}');
    }
    final body = reply.body as Map;
    // An unknown key holds no slot, so the slot is free either way.
    return Answered(body['ok'] == true || body['reason'] == 'invalid key');
  }

  @override
  Future<ProviderReply<TrialReply>> startTrial({
    required String email,
    required String machineId,
  }) async {
    final reply = await _post('/api/licence/trial', {
      'email': email,
      'machineId': machineId,
    });
    if (reply == null) return const Unreachable('no connection');
    final body = reply.body is Map ? reply.body as Map : const {};
    final reason = body['reason'] is String ? body['reason'] as String : null;
    return switch (reply.status) {
      200 => const Answered(TrialReply(started: true)),
      400 || 409 => Answered(TrialReply(started: false, reason: reason)),
      _ => Unreachable('HTTP ${reply.status}'),
    };
  }
}

/// [LicenceHttp] over `dart:io`, with a short timeout and no redirects.
Future<({int status, Object? body})> ioLicenceHttp(
  Uri url,
  Map<String, String> fields,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.postUrl(url);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(fields));
    final response = await request.close().timeout(const Duration(seconds: 20));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
    Object? body;
    try {
      body = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      body = null;
    }
    return (status: response.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}
