import 'account_api.dart';
import 'licence_models.dart';
import 'licence_provider.dart';

/// A provider that can move a licence to this PC (spec 040).
abstract interface class MovableLicenceProvider implements LicenceProvider {
  /// "Move the licence to this PC": frees the least recently seen PC.
  Future<ProviderReply<LicenceResult>> move({
    required String key,
    required String machineId,
  });
}

/// What a key request may carry in the Supabase edition (spec 040 §2).
const supabaseKeyFields = {'action', 'key', 'machineId', 'name', 'os'};

/// The `licence-key` Edge Function (contract §2). One call serves the first
/// activation and every periodic check; `move` and `deactivate` are the other
/// two. Only the public key goes in the headers.
class SupabaseLicenceProvider implements MovableLicenceProvider {
  SupabaseLicenceProvider({
    required this.baseUrl,
    required this.publishableKey,
    AuthHttp? http,
    ({String name, String os}) Function()? pc,
  }) : _http = http ?? ioAuthHttp,
       _pc = pc ?? (() => (name: '', os: ''));

  final Uri baseUrl;
  final String publishableKey;
  final AuthHttp _http;
  final ({String name, String os}) Function() _pc;

  @override
  String get id => 'supabase';

  Future<({int status, Object? body})?> _call(
    String action,
    String key,
    String machineId,
  ) async {
    final pc = _pc();
    final body = <String, Object?>{
      'action': action,
      'key': key,
      'machineId': machineId,
      if (pc.name.isNotEmpty) 'name': pc.name,
      if (pc.os.isNotEmpty) 'os': pc.os,
    };
    assert(supabaseKeyFields.containsAll(body.keys));
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    try {
      return await _http(
        baseUrl.replace(path: '$base/functions/v1/licence-key'),
        body,
        {'apikey': publishableKey, 'content-type': 'application/json'},
      );
    } on Object {
      return null;
    }
  }

  Future<ProviderReply<LicenceResult>> _result(
    String action,
    String key,
    String machineId,
  ) async {
    final reply = await _call(action, key, machineId);
    if (reply == null) return const Unreachable('no connection');
    // 400, 429 and 5xx are "no answer", like offline: the online window keeps running.
    if (reply.status != 200) return Unreachable('HTTP ${reply.status}');
    final result = LocalLicenceProvider.parseValidate(reply.body);
    return result == null
        ? const Unreachable('unexpected answer')
        : Answered(result);
  }

  @override
  Future<ProviderReply<LicenceResult>> activate({
    required String key,
    required String machineId,
  }) => _result('activate', key, machineId);

  @override
  Future<ProviderReply<LicenceResult>> validate({
    required String key,
    required String machineId,
  }) => _result('validate', key, machineId);

  @override
  Future<ProviderReply<LicenceResult>> move({
    required String key,
    required String machineId,
  }) => _result('move', key, machineId);

  @override
  Future<ProviderReply<bool>> deactivate({
    required String key,
    required String machineId,
  }) async {
    final reply = await _call('deactivate', key, machineId);
    if (reply == null) return const Unreachable('no connection');
    if (reply.status != 200 || reply.body is! Map) {
      return Unreachable('HTTP ${reply.status}');
    }
    final body = reply.body as Map;
    return Answered(body['ok'] == true || body['reason'] == 'invalid key');
  }

  @override
  Future<ProviderReply<TrialReply>> startTrial({
    required String email,
    required String machineId,
  }) async => const Unreachable('trials start from the account sign-in');
}
