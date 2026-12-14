import 'dart:math';

import '../state/job.dart';
import 'account_api.dart';
import 'account_controller.dart';
import 'licence_controller.dart';
import 'licence_models.dart';
import 'machine_identity.dart';

/// Server reservations gate metered trial jobs. A paid entitlement bypasses
/// quotas; the server independently checks the entitlement on every request.
class TrialQuota {
  TrialQuota({
    required this.baseUrl,
    required this.publishableKey,
    required this.account,
    required this.licence,
    AuthHttp? http,
  }) : _http = http ?? ioAuthHttp;

  final Uri baseUrl;
  final String publishableKey;
  final AccountController account;
  final LicenceController licence;
  final AuthHttp _http;
  final Map<Job, String> _pending = {};

  static String? actionFor(List<String> c) {
    if (c.length >= 2 && c[0] == 'flutter' && c[1] == 'build') {
      return c.contains('--ipa') ? 'build_ipa' : 'build';
    }
    if (c.length >= 2 && c[0] == 'flutter' && c[1] == 'run') return 'run';
    if (c.isNotEmpty && c[0] == 'sign') return 'ipa';
    if (c.isEmpty) return null;
    if (c[0] == 'publish') return 'release';
    if (c[0] == 'release' &&
        c.length > 1 &&
        !{'gate', 'check'}.contains(c[1])) {
      return 'release';
    }
    if (c[0] == 'testflight' && c.length > 1 && c[1] != 'status') {
      return 'release';
    }
    if (c[0] == 'appstore' && c.length > 1 && c[1] != 'status') {
      return 'release';
    }
    return null;
  }

  static String _id() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 15) | 64;
    b[8] = (b[8] & 63) | 128;
    final h = b.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<({int status, Object? body})?> _request(
    Map<String, Object?> body,
  ) async {
    try {
      final token = await account.accessToken();
      if (token == null) return null;
      final base = baseUrl.path.endsWith('/')
          ? baseUrl.path.substring(0, baseUrl.path.length - 1)
          : baseUrl.path;
      return await _http(
        baseUrl.replace(path: '$base/functions/v1/trial-quota'),
        body,
        {
          'apikey': publishableKey,
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
        },
      );
    } on Object {
      return null;
    }
  }

  Future<String?> authorize(Job job) async {
    final action = actionFor(job.command);
    if (action == null || licence.effective.tier != Tier.trial) return null;
    final osMachine = hashedOsMachineId();
    if (osMachine == null) {
      return 'This PC could not be identified for trial use. Contact support for recovery.';
    }
    final machine = await licence.machineIdForQuota();
    if (machine != osMachine) {
      return 'This PC identity changed. Contact support to restore trial access.';
    }
    final id = _id();
    final reply = await _request({
      'kind': 'reserve',
      'action': action,
      'operationId': id,
      'machineId': machine,
    });
    final result = reply?.body;
    if (reply?.status == 200 && result is Map && result['ok'] == true) {
      if (result['status'] == 'reserved') _pending[job] = id;
      return null;
    }
    if (result is Map && result['status'] == 'exhausted') {
      return 'Trial allowance for $action is used. Get Pro to continue.';
    }
    if (result is Map && result['status'] == 'other_pc') {
      return 'This account has already used its trial on another PC.';
    }
    if (result is Map && result['status'] == 'expired') {
      return 'Your trial has ended. Get Pro to continue.';
    }
    return 'Could not verify trial allowance. Check your connection and retry.';
  }

  Future<void> finished(Job job) async {
    final id = _pending.remove(job);
    if (id == null) return;
    final state = switch (job.status) {
      JobStatus.succeeded => 'succeeded',
      JobStatus.cancelled => 'cancelled',
      JobStatus.failed || JobStatus.running => 'failed',
    };
    await _request({
      'kind': 'settle',
      'operationId': id,
      'machineId': await licence.machineIdForQuota(),
      'state': state,
    });
  }

  Future<Map<String, Object?>?> status() async {
    final machine = hashedOsMachineId();
    if (machine == null || machine != await licence.machineIdForQuota()) {
      return null;
    }
    final reply = await _request({'kind': 'status', 'machineId': machine});
    final body = reply?.body;
    return reply?.status == 200 && body is Map
        ? body.map((key, value) => MapEntry('$key', value))
        : null;
  }
}
