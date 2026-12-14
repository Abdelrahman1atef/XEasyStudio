import 'dart:async';

import '../licence/account_api.dart';
import '../state/job.dart';

/// Only these values leave Studio. Commands, arguments, paths, device IDs and
/// Apple account fields are never included in a usage request.
class UsageTracker {
  UsageTracker({
    required this.baseUrl,
    required this.publishableKey,
    required this.accessToken,
    required this.hasSigningAccount,
    AuthHttp? http,
  }) : _http = http ?? ioAuthHttp;

  final Uri baseUrl;
  final String publishableKey;
  final Future<String?> Function() accessToken;
  final bool Function() hasSigningAccount;
  final AuthHttp _http;

  void record(String action, String phase) {
    unawaited(send(action, phase));
  }

  Future<void> send(String action, String phase) async {
    if (!const {
      'login',
      'build',
      'run',
      'ipa',
      'release',
      'signing_account',
    }.contains(action)) {
      return;
    }
    if (!const {
      'started',
      'succeeded',
      'failed',
      'cancelled',
      'state',
    }.contains(phase)) {
      return;
    }
    try {
      final token = await accessToken();
      if (token == null) return;
      final base = baseUrl.path.endsWith('/')
          ? baseUrl.path.substring(0, baseUrl.path.length - 1)
          : baseUrl.path;
      await _http(
        baseUrl.replace(path: '$base/functions/v1/usage'),
        {
          'action': action,
          'phase': phase,
          'hasSigningAccount': hasSigningAccount(),
        },
        {
          'apikey': publishableKey,
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
        },
      );
    } on Object {
      // Usage never blocks a build or sign-in. A future session can send new events.
    }
  }

  static List<String> actionsFor(List<String> command) {
    if (command.length < 2) return const [];
    if (command[0] == 'flutter' && command[1] == 'build') {
      return command.contains('--ipa')
          ? const ['build', 'ipa']
          : const ['build'];
    }
    if (command[0] == 'flutter' && command[1] == 'run') return const ['run'];
    if (command[0] == 'release' ||
        command[0] == 'publish' ||
        command[0] == 'testflight' ||
        command[0] == 'appstore') {
      return const ['release'];
    }
    return const [];
  }

  void jobStarted(Job job) {
    for (final action in actionsFor(job.command)) {
      record(action, 'started');
    }
  }

  void jobFinished(Job job) {
    final phase = switch (job.status) {
      JobStatus.succeeded => 'succeeded',
      JobStatus.failed => 'failed',
      JobStatus.cancelled => 'cancelled',
      JobStatus.running => 'started',
    };
    for (final action in actionsFor(job.command)) {
      record(action, phase);
    }
  }
}
