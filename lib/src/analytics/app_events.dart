import 'dart:async';

import '../../app/app_controller.dart';
import '../licence/account_api.dart';
import '../licence/command_gate.dart';
import '../licence/entitlements.dart';
import '../licence/licence_models.dart';
import '../licence/licence_state.dart';
import '../reports/error_report.dart';
import '../state/job.dart';
import '../usage/usage_tracker.dart';
// words. Never a message, path, project name, command line, device ID, Apple
// account detail, key or token value in the body. Unknown values are dropped
// here, before anything is sent; the server checks them again.

/// The events Studio may send.
const appEventNames = {
  'app_launch',
  'auth_success',
  'auth_fail',
  'feature_use',
  'pro_feature_use',
  'workflow',
  'app_error',
};

/// Who paid for the Pro feature that was used.
const appEventVias = {'paid', 'trial', 'campaign', 'free'};

/// The workflows that count (the same four the usage reporter knows).
const appEventWorkflows = {'build', 'run', 'ipa', 'release'};

/// How a workflow ended.
const appEventOutcomes = {'succeeded', 'failed', 'cancelled'};

/// What kind of problem happened. Never its text.
const appEventErrorClasses = {
  'cli_failed',
  'network',
  'licence',
  'signing_auth',
  'device',
  'toolchain',
  'unexpected',
};

/// Features that may be named: the sidebar pages and the Pro gates.
final appEventFeatures = <String>{
  for (final d in Destination.values) d.name,
  for (final f in ProFeature.values) f.name,
};

/// The property keys a request may carry, and the values each one accepts
/// (`null`: any of [appEventFeatures]).
const _propKeys = {'via', 'workflow', 'outcome', 'errorClass', 'feature'};

/// How a Pro feature is paid for in [licence], for `pro_feature_use`.
String appEventVia(EffectiveLicence licence) {
  if (licence.campaign) return 'campaign';
  return switch (licence.tier) {
    Tier.trial => 'trial',
    Tier.pro || Tier.team => 'paid',
    Tier.free => 'free',
  };
}

/// The problem class of a failed command, or `null` when the failure is part
/// of normal use (status reads, device lists, checks).
String? appEventErrorClassOfCommand(List<String> command) {
  final first = command.isEmpty ? '' : command.first;
  if (first == 'auth') {
    return command.length > 1 && command[1] == 'status' ? null : 'signing_auth';
  }
  if (first == 'install') return 'device';
  return switch (reportKindOf(command)) {
    ReportKind.setup => 'toolchain',
    ReportKind.build => 'cli_failed',
    _ => null,
  };
}

/// Sends the closed set of events to the `app-event` Edge Function.
///
/// Fire and forget: nothing waits for it, nothing is queued or retried, a
/// failure is dropped. It sends nothing while [enabled] says no, and at most
/// [maxPerMinute] events a minute.
class AppEvents {
  AppEvents({
    required this.baseUrl,
    required this.publishableKey,
    required this.accessToken,
    required this.enabled,
    required this.appVersion,
    required this.os,
    AuthHttp? http,
    DateTime Function()? now,
    this.maxPerMinute = 30,
  }) : _http = http ?? ioAuthHttp,
       _now = now ?? DateTime.now;

  final Uri baseUrl;
  final String publishableKey;

  /// The signed-in user's access token, or `null` before sign-in.
  final Future<String?> Function() accessToken;

  /// The user's choice ("Share anonymous usage statistics").
  final bool Function() enabled;
  final String appVersion;

  /// A coarse name only (`windows`, `linux`), no version or PC name.
  final String os;
  final int maxPerMinute;
  final AuthHttp _http;
  final DateTime Function() _now;

  final List<DateTime> _recent = [];
  final Set<String> _seenFeatures = {};
  bool _launched = false;

  /// The body for [event], or `null` when it must not be sent. Unknown event
  /// names, property keys and values are refused, not trimmed.
  Map<String, Object?>? body(
    String event, [
    Map<String, String> props = const {},
  ]) {
    if (!appEventNames.contains(event)) return null;
    final clean = <String, String>{};
    for (final entry in props.entries) {
      if (!_propKeys.contains(entry.key) || !_allowed(entry.key, entry.value)) {
        return null;
      }
      clean[entry.key] = entry.value;
    }
    return {
      'event': event,
      'appVersion': appVersion.length > 40
          ? appVersion.substring(0, 40)
          : appVersion,
      'os': os.length > 20 ? os.substring(0, 20) : os,
      'props': clean,
    };
  }

  static bool _allowed(String key, String value) => switch (key) {
    'via' => appEventVias.contains(value),
    'workflow' => appEventWorkflows.contains(value),
    'outcome' => appEventOutcomes.contains(value),
    'errorClass' => appEventErrorClasses.contains(value),
    'feature' => appEventFeatures.contains(value),
    _ => false,
  };

  bool _allowedNow() {
    final now = _now();
    _recent.removeWhere((t) => now.difference(t) >= const Duration(minutes: 1));
    if (_recent.length >= maxPerMinute) return false;
    _recent.add(now);
    return true;
  }

  /// Sends one event now. Returns whether a request was made (tests).
  Future<bool> send(
    String event, [
    Map<String, String> props = const {},
  ]) async {
    try {
      if (!enabled()) return false;
      final payload = body(event, props);
      if (payload == null || !_allowedNow()) return false;
      final token = await accessToken();
      final base = baseUrl.path.endsWith('/')
          ? baseUrl.path.substring(0, baseUrl.path.length - 1)
          : baseUrl.path;
      await _http(
        baseUrl.replace(path: '$base/functions/v1/app-event'),
        payload,
        {
          'apikey': publishableKey,
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
      );
      return true;
    } on Object {
      // Statistics never block or break the app. The event is dropped.
      return false;
    }
  }

  void _fire(String event, [Map<String, String> props = const {}]) =>
      unawaited(send(event, props));

  /// Once per start of the app, signed in or not.
  void launch() {
    if (_launched) return;
    _launched = true;
    _fire('app_launch');
  }

  void authSuccess() => _fire('auth_success');
  void authFail() => _fire('auth_fail');

  /// A page was opened, once per page and start.
  void featureUse(String feature) {
    if (!_seenFeatures.add(feature)) return;
    _fire('feature_use', {'feature': feature});
  }

  void proFeatureUse(EffectiveLicence licence, ProFeature feature) => _fire(
    'pro_feature_use',
    {'via': appEventVia(licence), 'feature': feature.name},
  );

  void workflow(String workflow, String outcome) =>
      _fire('workflow', {'workflow': workflow, 'outcome': outcome});

  void error(String errorClass) =>
      _fire('app_error', {'errorClass': errorClass});

  /// A Pro command started on an entitled plan.
  void jobStarted(Job job, EffectiveLicence licence) {
    final feature = proFeatureOfCommand(job.command);
    if (feature != null) proFeatureUse(licence, feature);
  }

  /// A job ended: its workflow result, and the problem class when it failed.
  void jobFinished(Job job) {
    final outcome = switch (job.status) {
      JobStatus.succeeded => 'succeeded',
      JobStatus.failed => 'failed',
      JobStatus.cancelled => 'cancelled',
      JobStatus.running => null,
    };
    if (outcome == null) return;
    for (final action in UsageTracker.actionsFor(job.command)) {
      workflow(action, outcome);
    }
    if (job.status == JobStatus.failed) {
      final errorClass = appEventErrorClassOfCommand(job.command);
      if (errorClass != null) error(errorClass);
    }
  }
}
