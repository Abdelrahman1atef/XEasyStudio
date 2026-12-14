import 'dart:convert';

part 'project_events.dart';

/// One NDJSON event from `xcross â€¦ --json` (schemas:
/// v 1).
sealed class XcrossEvent {
  const XcrossEvent();

  /// The event on [line], or `null` for a line that is not a known v1 event
  /// (plain text, other JSON, newer event types).
  static XcrossEvent? tryParse(String line) => split(line).event;

  /// Splits [line] into leading text and an event. Tools that write straight
  /// to stdout can leave a partial line, so an event may follow text on the
  /// same line.
  static ({String text, XcrossEvent? event}) split(String line) {
    final trimmed = line.trim();
    if (trimmed.startsWith('{')) {
      final event = _decode(trimmed);
      if (event != null) return (text: '', event: event);
    }
    final start = line.indexOf('{"v":1,"type":');
    if (start > 0) {
      final event = _decode(line.substring(start).trim());
      if (event != null) return (text: line.substring(0, start), event: event);
    }
    return (text: line, event: null);
  }

  static XcrossEvent? _decode(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (json is! Map<String, Object?> || json['v'] != 1) return null;
    return switch (json['type']) {
      'devicelog' => DeviceLogLine.fromJson(json),
      'diagnosis' => PushDiagnosis.fromJson(json),
      'appinfo' => AppInfo.fromJson(json),
      'app' => InstalledApp.fromJson(json),
      'device' => ConnectedDevice.fromJson(json),
      'devices' => DeviceSnapshot.fromJson(json),
      'crash' => CrashReport.fromJson(json),
      'notice' => Notice('${json['message'] ?? ''}'),
      'step' => BuildStep.fromJson(json),
      'progress' => BuildProgress.fromJson(json),
      'log' => BuildLog.fromJson(json),
      'warning' || 'error' => BuildIssue.fromJson(json),
      'artifact' => BuildArtifact.fromJson(json),
      'check' => DoctorCheckResult.fromJson(json),
      'flutter_sdks' => FlutterSdkStatus.fromJson(json),
      'bundle_id' => BundleIdStatus.fromJson(json),
      // Feature 022: the release steps.
      'release_check' => ReleaseCheckReport.fromJson(json),
      'release_gate' => ReleaseGateResult.fromJson(json),
      'publish' => PublishEvent.fromJson(json),
      'testflight_status' => TestFlightStatus.fromJson(json),
      'appstore_status' => AppStoreStatus.fromJson(json),
      // Feature 023: the app icon set.
      'icons_check' => IconsCheckReport.fromJson(json),
      'icons_generate' => IconsGenerateResult.fromJson(json),
      // Feature 024: the icon and splash studio.
      'icons_preview' => IconsPreview.fromJson(json),
      'splash_generate' => SplashGenerateResult.fromJson(json),
      'splash_check' => SplashCheckReport.fromJson(json),
      'project_version' => ProjectVersion.fromJson(json),
      // Feature 051: the iOS setup check and its fixes.
      'project_inspect' => ProjectInspectReport.fromJson(json),
      'project_bundle_id_change' ||
      'project_firebase_import' => ProjectFilesChange.fromJson(json),
      'appstore_app' => AppStoreApp.fromJson(json),
      // Features 027 and 028: permissions, capabilities, plugin actions.
      'permissions' => PermissionsReport.fromJson(json),
      'permissions_change' ||
      'capabilities_change' => ProjectChange.fromJson(json),
      'capabilities' => CapabilitiesReport.fromJson(json),
      'plugin_status' => PluginStatusReport.fromJson(json),
      'plugin_readiness' => PluginReadinessReport.fromJson(json),
      'plugin_upgrade' => PluginUpgradeReport.fromJson(json),
      // Feature 026: how the user signed in.
      'auth_status' => AuthStatusReport.fromJson(json),
      // Feature 031: whose account a key belongs to.
      'asc_account' => AccountDetailsReport.fromJson(json),
      // Feature 032: a fresh iOS project made ready.
      'ios_prepare' => IosPrepareReport.fromJson(json),
      // Which engine answered (the app refuses others).
      'engine_info' => EngineInfoReport(json),
      // Feature 048: live iPhone screen (`xcross screen stream --json`).
      'screen_preparing' => ScreenPreparing(
        step: _string(json['step']) ?? '',
        detail: _string(json['detail']) ?? '',
      ),
      'screen_device' => ScreenDevice(_string(json['productType']) ?? ''),
      'screen_ready' => ScreenReady.fromJson(json),
      'screen_stats' => ScreenStats(
        fps: _double(json['fps']) ?? 0,
        mbps: _double(json['mbps']) ?? 0,
      ),
      'touch_setup' => TouchSetupStep(
        step: _string(json['step']) ?? '',
        detail: _string(json['detail']) ?? '',
      ),
      'touch_setup_done' => TouchSetupDone(
        ok: json['ok'] == true,
        bundleId: _string(json['bundleId']),
        step: _string(json['step']),
        message: _string(json['message']) ?? '',
      ),
      'screen_touch' => ScreenTouchState(
        starting: json['state'] == 'starting',
        available: json['available'] == true,
        fast: json['fast'] == true,
        reason: _string(json['reason']),
        message: _string(json['message']) ?? '',
      ),
      'screen_end' => ScreenEnd(
        reason: _string(json['reason']) ?? 'error',
        message: _string(json['message']) ?? '',
      ),
      'screen_devices' => ScreenSmoothDevices([
        for (final d in (json['devices'] as List?) ?? const [])
          if (d is Map && d['serial'] is String) d['serial'] as String,
      ]),
      'screen_driver' => ScreenDriverStatus({
        for (final d in (json['devices'] as List?) ?? const [])
          if (d is Map && d['serial'] is String)
            d['serial'] as String: _string(d['state']) ?? 'other',
      }),
      'screen_driver_change' => ScreenDriverChange(
        ok: json['ok'] == true,
        message: _string(json['message']) ?? '',
        replug: json['replug'] == true,
        rolledBack: json['rolledBack'] == true,
      ),
      'done' => BuildDone(
        json['exitCode'] is int ? json['exitCode']! as int : 1,
      ),
      _ => null,
    };
  }
}

String? _string(Object? value) => value is String ? value : null;

/// `devicelog`: one line of the iPhone's system log.
class DeviceLogLine extends XcrossEvent {
  const DeviceLogLine({
    required this.time,
    required this.process,
    required this.pid,
    required this.level,
    required this.message,
    this.subsystem,
    this.category,
    this.highlight,
  });

  factory DeviceLogLine.fromJson(Map<String, Object?> json) => DeviceLogLine(
    time: _string(json['time']) ?? '',
    process: _string(json['process']) ?? '?',
    pid: json['pid'] is int ? json['pid']! as int : 0,
    level: _string(json['level']) ?? 'notice',
    message: _string(json['message']) ?? '',
    subsystem: _string(json['subsystem']),
    category: _string(json['category']),
    highlight: _string(json['highlight']),
  );

  final String time;
  final String process;
  final int pid;
  final String level;
  final String message;
  final String? subsystem;
  final String? category;

  /// `registration`, `delivery` or `error` for push-preset lines.
  final String? highlight;

  /// `HH:MM:SS.mmm` from the device timestamp.
  String get clock {
    final t = time.indexOf('T');
    if (t < 0) return time;
    final rest = time.substring(t + 1);
    final dot = rest.indexOf('.');
    if (dot < 0) return rest;
    final fraction = rest.substring(dot + 1).padRight(3, '0').substring(0, 3);
    return '${rest.substring(0, dot)}.$fraction';
  }

  /// The line as `xcross logs` prints it without `--json`.
  String toText() =>
      '${highlight == null ? '' : 'â˜… '}$clock $process[$pid] '
      '${level.isEmpty ? '?' : level[0].toUpperCase()} $message';
}

/// `diagnosis`: the push preset's verdict.
class PushDiagnosis extends XcrossEvent {
  const PushDiagnosis({
    required this.bundleId,
    required this.entitlement,
    required this.appSeen,
    required this.registrationSeen,
    required this.deliverySeen,
    required this.permissionDenied,
    required this.verdict,
    required this.hint,
  });

  factory PushDiagnosis.fromJson(Map<String, Object?> json) => PushDiagnosis(
    bundleId: _string(json['bundleId']) ?? '',
    entitlement: _string(json['entitlement']),
    appSeen: json['appSeen'] == true,
    registrationSeen: json['registrationSeen'] == true,
    deliverySeen: json['deliverySeen'] == true,
    permissionDenied: json['permissionDenied'] == true,
    verdict: _string(json['verdict']) ?? '',
    hint: _string(json['hint']) ?? '',
  );

  final String bundleId;
  final String? entitlement;
  final bool appSeen;
  final bool registrationSeen;
  final bool deliverySeen;
  final bool permissionDenied;
  final String verdict;
  final String hint;
}

/// `appinfo`: an installed app's signer and entitlements.
class AppInfo extends XcrossEvent {
  const AppInfo({
    required this.bundleId,
    required this.signer,
    required this.entitlements,
    required this.associatedDomains,
    this.name,
    this.version,
    this.build,
    this.executable,
    this.teamId,
    this.push,
  });

  factory AppInfo.fromJson(Map<String, Object?> json) => AppInfo(
    bundleId: _string(json['bundleId']) ?? '',
    name: _string(json['name']),
    version: _string(json['version']),
    build: _string(json['build']),
    executable: _string(json['executable']),
    signer: _string(json['signer']) ?? 'other',
    teamId: _string(json['teamId']),
    entitlements: json['entitlements'] is Map
        ? (json['entitlements']! as Map).cast<String, Object?>()
        : const {},
    push: _string(json['push']),
    associatedDomains: [
      if (json['associatedDomains'] case final List<Object?> domains)
        for (final domain in domains) '$domain',
    ],
  );

  final String bundleId;
  final String? name;
  final String? version;
  final String? build;
  final String? executable;
  final String signer;
  final String? teamId;
  final Map<String, Object?> entitlements;

  /// `aps-environment`, `null` when missing.
  final String? push;
  final List<String> associatedDomains;
}

/// `app`: one installed user app (from `xcross app list`).
class InstalledApp extends XcrossEvent {
  const InstalledApp({
    required this.bundleId,
    this.name,
    this.version,
    this.build,
    this.executable,
  });

  factory InstalledApp.fromJson(Map<String, Object?> json) => InstalledApp(
    bundleId: _string(json['bundleId']) ?? '',
    name: _string(json['name']),
    version: _string(json['version']),
    build: _string(json['build']),
    executable: _string(json['executable']),
  );

  final String bundleId;
  final String? name;
  final String? version;
  final String? build;
  final String? executable;

  String get label => name == null ? bundleId : '$name ($bundleId)';
}

/// `device`: one connected iPhone (from `xcross devices`).
class ConnectedDevice extends XcrossEvent {
  const ConnectedDevice({
    required this.udid,
    required this.name,
    required this.connection,
    this.osVersion,
  });

  factory ConnectedDevice.fromJson(Map<String, Object?> json) =>
      ConnectedDevice(
        udid: _string(json['udid']) ?? '',
        name: _string(json['name']) ?? 'iPhone',
        osVersion: _string(json['osVersion']),
        connection: _string(json['connection']) ?? 'usb',
      );

  final String udid;
  final String name;
  final String? osVersion;
  final String connection;

  /// iOS 15/16 open apps through a developer disk image or from the icon.
  bool get legacy {
    final major = int.tryParse((osVersion ?? '').split('.').first);
    return major != null && major < 17;
  }
}

/// `crash`: one crash report on the device.
class CrashReport extends XcrossEvent {
  const CrashReport({
    required this.name,
    required this.process,
    required this.time,
    this.exceptionType,
  });

  factory CrashReport.fromJson(Map<String, Object?> json) => CrashReport(
    name: _string(json['name']) ?? '',
    process: _string(json['process']) ?? '?',
    time: _string(json['time']) ?? '',
    exceptionType: _string(json['exceptionType']),
  );

  final String name;
  final String process;
  final String time;
  final String? exceptionType;
}

/// `notice`: status such as "waiting for Runner".
class Notice extends XcrossEvent {
  const Notice(this.message);
  final String message;
}

/// `engine_info`: `xcross engine info --json`, kept raw for
/// EngineIdentity.fromJson.
class EngineInfoReport extends XcrossEvent {
  const EngineInfoReport(this.json);
  final Map<String, Object?> json;
}

/// `screen_preparing` (feature 048): a step before the picture starts.
class ScreenPreparing extends XcrossEvent {
  const ScreenPreparing({required this.step, required this.detail});
  final String step;
  final String detail;
}

/// `screen_device` (feature 048): the model id the phone reported.
class ScreenDevice extends XcrossEvent {
  const ScreenDevice(this.productType);
  final String productType;
}

/// `screen_ready` (feature 048): the live picture is on 127.0.0.1.
class ScreenReady extends XcrossEvent {
  const ScreenReady({
    required this.url,
    required this.viewer,
    required this.codec,
    required this.width,
    required this.height,
    required this.method,
    required this.touch,
  });

  factory ScreenReady.fromJson(Map<String, Object?> json) => ScreenReady(
    url: _string(json['url']) ?? '',
    viewer: _string(json['viewer']) ?? '',
    codec: _string(json['codec']) ?? 'h264',
    width: (json['width'] as num?)?.toInt() ?? 0,
    height: (json['height'] as num?)?.toInt() ?? 0,
    method: _string(json['method']) ?? '',
    touch: json['touch'] == true,
  );

  /// The raw stream (`stream.h264`).
  final String url;

  /// The hardware-decoding viewer page.
  final String viewer;
  final String codec;
  final int width;
  final int height;

  /// `quicktime`, `coredevice` or `screenshot`.
  final String method;
  final bool touch;
}

/// `screen_touch` (feature 048): touch through the touch helper on the iPhone
/// (Studio's fast one, or WebDriverAgent) â€” starting, on, or off with a
/// reason (`not_installed`,
/// `error`).
class ScreenTouchState extends XcrossEvent {
  const ScreenTouchState({
    required this.starting,
    required this.available,
    required this.reason,
    required this.message,
    this.fast = false,
  });
  final bool starting;
  final bool available;

  /// Studio's own touch helper (faster taps) rather than WebDriverAgent.
  final bool fast;
  final String? reason;
  final String message;
}

/// `touch_setup` (feature 048): a step of installing the touch helper
/// (`download`, `prepare`, `sign`, `install`).
class TouchSetupStep extends XcrossEvent {
  const TouchSetupStep({required this.step, required this.detail});
  final String step;
  final String detail;
}

/// `touch_setup_done` (feature 048): the touch helper install finished.
class TouchSetupDone extends XcrossEvent {
  const TouchSetupDone({
    required this.ok,
    required this.bundleId,
    required this.step,
    required this.message,
  });
  final bool ok;
  final String? bundleId;

  /// The step that failed, when it did.
  final String? step;
  final String message;
}

/// `screen_stats` (feature 048): every 2 s while live.
class ScreenStats extends XcrossEvent {
  const ScreenStats({required this.fps, required this.mbps});
  final double fps;
  final double mbps;
}

/// `screen_devices` (feature 048): serials of the iPhones on the Smooth mode
/// driver (not listed by Apple's device service).
class ScreenSmoothDevices extends XcrossEvent {
  const ScreenSmoothDevices(this.serials);
  final List<String> serials;
}

/// `screen_driver` (feature 048): each plugged-in iPhone's USB driver, by
/// serial: `smooth` (Smooth mode on), `apple`, or `other`.
class ScreenDriverStatus extends XcrossEvent {
  const ScreenDriverStatus(this.states);
  final Map<String, String> states;
}

/// `screen_driver_change` (feature 048): the result of a Smooth mode switch.
class ScreenDriverChange extends XcrossEvent {
  const ScreenDriverChange({
    required this.ok,
    required this.message,
    required this.replug,
    required this.rolledBack,
  });
  final bool ok;
  final String message;

  /// Windows needs the cable unplugged and plugged in again to finish.
  final bool replug;

  /// The switch failed and the previous driver was put back.
  final bool rolledBack;
}

/// `screen_end` (feature 048): why the picture stopped.
class ScreenEnd extends XcrossEvent {
  const ScreenEnd({required this.reason, required this.message});

  /// `stopped`, `unplugged`, `locked`, `not_trusted`, `driver_needed`,
  /// `helper_missing` or `error`.
  final String reason;
  final String message;
}

// Build events (XCROSS_EVENTS=ndjson, feature 012).

/// `step`: a build step started, finished or failed.
class BuildStep extends XcrossEvent {
  const BuildStep({
    required this.name,
    required this.status,
    this.message,
    this.elapsedMs,
  });

  factory BuildStep.fromJson(Map<String, Object?> json) => BuildStep(
    name: _string(json['name']) ?? '',
    status: _string(json['status']) ?? 'start',
    message: _string(json['message']),
    elapsedMs: json['elapsedMs'] is int ? json['elapsedMs']! as int : null,
  );

  final String name;

  /// `start`, `done` or `failed`.
  final String status;
  final String? message;
  final int? elapsedMs;
}

/// `progress`: a download or extraction; [fraction] is null when unknown.
class BuildProgress extends XcrossEvent {
  const BuildProgress({required this.label, this.fraction});

  factory BuildProgress.fromJson(Map<String, Object?> json) => BuildProgress(
    label: _string(json['label']) ?? '',
    fraction: json['fraction'] is num
        ? (json['fraction']! as num).toDouble()
        : null,
  );

  final String label;
  final double? fraction;
}

/// `log`: a line the CLI printed (status, trace, step output, raw output).
class BuildLog extends XcrossEvent {
  const BuildLog({
    required this.level,
    required this.message,
    this.stream,
    this.step,
  });

  factory BuildLog.fromJson(Map<String, Object?> json) => BuildLog(
    level: _string(json['level']) ?? 'info',
    message: _string(json['message']) ?? '',
    stream: _string(json['stream']),
    step: _string(json['step']),
  );

  final String level;
  final String message;
  final String? stream;
  final String? step;
}

/// `warning` / `error`: a problem with its stable code and fix hint.
class BuildIssue extends XcrossEvent {
  const BuildIssue({
    required this.isError,
    required this.message,
    this.code,
    this.hint,
  });

  factory BuildIssue.fromJson(Map<String, Object?> json) => BuildIssue(
    isError: json['type'] == 'error',
    code: _string(json['code']),
    message: _string(json['message']) ?? '',
    hint: _string(json['hint']),
  );

  final bool isError;
  final String? code;
  final String message;
  final String? hint;
}

/// `artifact`: a built `.app` or `.ipa`.
class BuildArtifact extends XcrossEvent {
  const BuildArtifact({required this.kind, required this.path});

  factory BuildArtifact.fromJson(Map<String, Object?> json) => BuildArtifact(
    kind: _string(json['kind']) ?? 'app',
    path: _string(json['path']) ?? '',
  );

  /// `app` or `ipa`.
  final String kind;
  final String path;
}

/// `check`: one doctor check.
class DoctorCheckResult extends XcrossEvent {
  const DoctorCheckResult({
    required this.section,
    required this.name,
    required this.status,
    required this.message,
    this.path,
  });

  factory DoctorCheckResult.fromJson(Map<String, Object?> json) =>
      DoctorCheckResult(
        section: _string(json['section']) ?? '',
        name: _string(json['name']) ?? '',
        status: _string(json['status']) ?? 'success',
        message: _string(json['message']) ?? '',
        path: _string(json['path']),
      );

  final String section;
  final String name;

  /// `success`, `warning` or `failure`.
  final String status;
  final String message;
  final String? path;
}

/// `done`: the command finished with [exitCode].
class BuildDone extends XcrossEvent {
  const BuildDone(this.exitCode);
  final int exitCode;
}

/// `flutter_sdks`: the Flutter used for iOS builds and the fix for a missing
/// iOS compiler (from `xcross flutter sdk list --json`, feature 014).
class FlutterSdkStatus extends XcrossEvent {
  const FlutterSdkStatus({
    required this.platform,
    required this.managed,
    required this.available,
    this.activeRoot,
    this.activeVersion,
    this.activeManaged = false,
    this.compiler = 'unknown',
    this.detail,
    this.suggested,
  });

  factory FlutterSdkStatus.fromJson(Map<String, Object?> json) {
    final active = json['active'] is Map
        ? (json['active']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    return FlutterSdkStatus(
      platform: _string(json['platform']) ?? '',
      activeRoot: _string(active['root']),
      activeVersion: _string(active['version']),
      activeManaged: active['managed'] == true,
      compiler: _string(active['compiler']) ?? 'unknown',
      detail: _string(active['detail']),
      managed: [
        if (json['managed'] case final List<Object?> list)
          for (final sdk in list)
            if (sdk case {'version': final String version}) version,
      ],
      available: [
        if (json['available'] case final List<Object?> list)
          for (final version in list) '$version',
      ],
      suggested: _string(json['suggested']),
    );
  }

  final String platform;
  final String? activeRoot;
  final String? activeVersion;

  /// True when iOS builds use a Flutter that xcross installed.
  final bool activeManaged;

  /// `available`, `missing` or `unknown`.
  final String compiler;
  final String? detail;

  /// Versions xcross installed.
  final List<String> managed;

  /// Versions with an iOS compiler for this computer, newest first.
  final List<String> available;

  /// The version `xcross flutter sdk auto` would install, when needed.
  final String? suggested;
}

/// `bundle_id`: the App ID the open project is signed under (from
/// `xcross project bundle-id --json`, feature 016).
class BundleIdStatus extends XcrossEvent {
  const BundleIdStatus({
    required this.next,
    this.bundleId,
    this.saved,
    this.override,
    this.settingsPath,
  });

  factory BundleIdStatus.fromJson(Map<String, Object?> json) => BundleIdStatus(
    bundleId: _string(json['bundleId']),
    saved: _string(json['saved']),
    override: _string(json['override']),
    settingsPath: _string(json['settingsPath']),
    next: _string(json['next']) ?? 'original',
  );

  final String? bundleId;

  /// `original`, `prefixed`, or `null` when nothing is saved.
  final String? saved;

  /// `XCROSS_BUNDLE_ID`, when set.
  final String? override;
  final String? settingsPath;

  /// What the next build uses: `original` or `prefixed`.
  final String next;

  bool get usesRealAppId => next == 'original';
}

/// `devices`: the full list of connected iPhones, from
/// `xcross devices --watch --json` (feature 017), at start and after every
/// change.
class DeviceSnapshot extends XcrossEvent {
  const DeviceSnapshot(this.devices);

  factory DeviceSnapshot.fromJson(Map<String, Object?> json) => DeviceSnapshot([
    if (json['devices'] case final List<Object?> list)
      for (final entry in list)
        if (entry is Map<String, Object?>) ConnectedDevice.fromJson(entry),
  ]);

  final List<ConnectedDevice> devices;
}

Map<String, Object?> _map(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const <String, Object?>{};

List<Map<String, Object?>> _maps(Object? value) => [
  if (value is List)
    for (final entry in value)
      if (entry is Map) entry.cast<String, Object?>(),
];

/// One issue of `xcross release check` (feature 018).
class ReleaseIssue {
  const ReleaseIssue({
    required this.code,
    required this.severity,
    required this.message,
    this.hint,
    this.path,
    this.fix,
  });

  factory ReleaseIssue.fromJson(Map<String, Object?> json) => ReleaseIssue(
    code: _string(json['code']) ?? '',
    severity: _string(json['severity']) ?? 'info',
    message: _string(json['message']) ?? '',
    hint: _string(json['hint']),
    path: _string(json['path']),
    fix: switch (json['fix']) {
      final List<Object?> args
          when args.isNotEmpty && args.every((arg) => arg is String) =>
        args.cast<String>(),
      _ => null,
    },
  );

  final String code;

  /// `error`, `warning` or `info`.
  final String severity;
  final String message;
  final String? hint;
  final String? path;

  /// The xcross arguments that fix it in the project (engines that know a
  /// fix send them; older ones never do): Studio shows a Fix button.
  final List<String>? fix;
}

/// `release_check`: `xcross release check --json`.
class ReleaseCheckReport extends XcrossEvent {
  const ReleaseCheckReport({
    required this.configuration,
    required this.issues,
    this.input,
  });

  factory ReleaseCheckReport.fromJson(Map<String, Object?> json) =>
      ReleaseCheckReport(
        input: _string(json['input']),
        configuration: _map(json['configuration']),
        issues: [
          for (final issue in _maps(json['issues']))
            ReleaseIssue.fromJson(issue),
        ],
      );

  final String? input;
  final Map<String, Object?> configuration;
  final List<ReleaseIssue> issues;

  int get errors => issues.where((i) => i.severity == 'error').length;
  int get warnings => issues.where((i) => i.severity == 'warning').length;
}

/// `release_gate`: `xcross release gate --json` (feature 022).
class ReleaseGateResult extends XcrossEvent {
  const ReleaseGateResult(this.steps);

  factory ReleaseGateResult.fromJson(Map<String, Object?> json) =>
      ReleaseGateResult([
        for (final step in _maps(json['steps']))
          (
            name: _string(step['name']) ?? '',
            passed: step['passed'] == true,
            skipped: step['skipped'] == true,
            tail: [
              if (step['tail'] case final List<Object?> lines)
                for (final line in lines) '$line',
            ],
            issues: [
              for (final issue in _maps(step['issues']))
                GateIssue.fromJson(issue),
            ],
          ),
      ]);

  final List<GateStep> steps;

  bool get passed => steps.isNotEmpty && steps.every((s) => s.passed);
}

/// One step of `release_gate`. [skipped]: nothing to run (no tests).
typedef GateStep = ({
  String name,
  bool passed,
  bool skipped,
  List<String> tail,
  List<GateIssue> issues,
});

/// One `flutter analyze` issue in a `release_gate` step.
class GateIssue {
  const GateIssue({
    required this.severity,
    required this.message,
    required this.location,
    required this.code,
  });

  factory GateIssue.fromJson(Map<String, Object?> json) => GateIssue(
    severity: _string(json['severity']) ?? 'info',
    message: _string(json['message']) ?? '',
    location: [
      _string(json['file']) ?? '',
      if (json['line'] case final int line) '$line',
      if (json['column'] case final int column) '$column',
    ].join(':'),
    code: _string(json['code']) ?? '',
  );

  /// `error`, `warning` or `info`.
  final String severity;
  final String message;

  /// `lib/a.dart:7:30`.
  final String location;
  final String code;

  /// `info Â· <message> Â· lib/a.dart:7:30 (deprecated_member_use)`.
  String render() => '$severity Â· $message Â· $location ($code)';
}

/// `publish`: one event of `xcross publish --json` (feature 019).
class PublishEvent extends XcrossEvent {
  const PublishEvent(this.event, this.fields);

  factory PublishEvent.fromJson(Map<String, Object?> json) =>
      PublishEvent(_string(json['event']) ?? '', json);

  /// `start`, `progress`, `uploaded`, `state`, `issue`, `published`, `note`.
  final String event;
  final Map<String, Object?> fields;
}

/// `testflight_status`: `xcross testflight status --json` (feature 020).
class TestFlightStatus extends XcrossEvent {
  const TestFlightStatus(this.builds);

  factory TestFlightStatus.fromJson(Map<String, Object?> json) =>
      TestFlightStatus(_maps(json['builds']));

  /// `version`, `buildNumber`, `processingState`, `internalBuildState`,
  /// `externalBuildState`, `groups`, â€¦
  final List<Map<String, Object?>> builds;
}

/// `appstore_status`: `xcross appstore status --json` (feature 021).
class AppStoreStatus extends XcrossEvent {
  const AppStoreStatus({
    this.version,
    this.state,
    this.build,
    this.submissions = const [],
  });

  factory AppStoreStatus.fromJson(Map<String, Object?> json) => AppStoreStatus(
    version: _string(json['version']),
    state: _string(json['state']),
    build: _string(json['build']),
    submissions: _maps(json['submissions']),
  );

  final String? version;
  final String? state;
  final String? build;
  final List<Map<String, Object?>> submissions;
}

double? _double(Object? value) => value is num ? value.toDouble() : null;

/// One slot of `icons_check` (feature 023).
class IconSlotStatus {
  const IconSlotStatus({
    required this.role,
    required this.label,
    required this.idiom,
    required this.points,
    required this.scale,
    required this.pixels,
    required this.status,
    required this.required,
    this.file,
    this.actual,
  });

  factory IconSlotStatus.fromJson(Map<String, Object?> json) => IconSlotStatus(
    role: _string(json['role']) ?? '',
    label: _string(json['label']) ?? '',
    idiom: _string(json['idiom']) ?? '',
    points: _double(json['points']) ?? 0,
    scale: json['scale'] is int ? json['scale']! as int : 1,
    pixels: json['pixels'] is int ? json['pixels']! as int : 0,
    status: _string(json['status']) ?? 'missing',
    required: json['required'] == true,
    file: _string(json['file']),
    actual: _string(json['actual']),
  );

  /// `notification`, `settings`, `spotlight`, `home`, `ipadHome`,
  /// `ipadProHome`, `appStore`.
  final String role;
  final String label;

  /// `iphone`, `ipad`, `ios-marketing`, `universal`.
  final String idiom;
  final double points;
  final int scale;
  final int pixels;

  /// `ok`, `missing`, `wrong_size`, `unreadable`.
  final String status;
  final bool required;
  final String? file;
  final String? actual;

  String get pointsText =>
      points == points.roundToDouble() ? '${points.round()}' : '$points';
}

/// `placement` of `icons_check`: fractions of the icon's side.
class IconPlacementInfo {
  const IconPlacementInfo({
    required this.offset,
    required this.outsideMask,
    required this.prerounded,
    required this.transparent,
    required this.fullBleed,
    this.background,
    this.box,
  });

  factory IconPlacementInfo.fromJson(Map<String, Object?> json) {
    List<double>? numbers(Object? value) =>
        value is List ? [for (final item in value) _double(item) ?? 0] : null;
    final offset = numbers(json['offset']) ?? const [0, 0];
    final box = numbers(json['box']);
    return IconPlacementInfo(
      background: _string(json['background']),
      box: box != null && box.length == 4
          ? (left: box[0], top: box[1], width: box[2], height: box[3])
          : null,
      offset: (
        dx: offset.isNotEmpty ? offset[0] : 0,
        dy: offset.length > 1 ? offset[1] : 0,
      ),
      outsideMask: _double(json['outsideMask']) ?? 0,
      prerounded: json['prerounded'] == true,
      transparent: json['transparent'] == true,
      fullBleed: json['fullBleed'] == true,
    );
  }

  /// `#RRGGBB`, or null for full-bleed artwork.
  final String? background;
  final ({double left, double top, double width, double height})? box;
  final ({double dx, double dy}) offset;
  final double outsideMask;
  final bool prerounded;
  final bool transparent;
  final bool fullBleed;
}

/// `icons_check`: `xcross icons check --json` (feature 023).
class IconsCheckReport extends XcrossEvent {
  const IconsCheckReport({
    required this.slots,
    required this.issues,
    this.path,
    this.style,
    this.source,
    this.placement,
  });

  factory IconsCheckReport.fromJson(Map<String, Object?> json) =>
      IconsCheckReport(
        path: _string(json['path']),
        style: _string(json['style']),
        source: _string(json['source']),
        slots: [
          for (final slot in _maps(json['slots']))
            IconSlotStatus.fromJson(slot),
        ],
        placement: json['placement'] is Map
            ? IconPlacementInfo.fromJson(_map(json['placement']))
            : null,
        issues: [
          for (final issue in _maps(json['issues']))
            ReleaseIssue.fromJson({...issue, 'path': issue['file']}),
        ],
      );

  /// The `.appiconset` folder; null when the project has none.
  final String? path;

  /// `all-sizes` or `single-size`.
  final String? style;

  /// The file placement was measured on (the App Store icon).
  final String? source;
  final List<IconSlotStatus> slots;
  final IconPlacementInfo? placement;
  final List<ReleaseIssue> issues;

  int get errors => issues.where((i) => i.severity == 'error').length;
  int get warnings => issues.where((i) => i.severity == 'warning').length;
}

/// `icons_generate`: `xcross icons generate â€¦ --json` (feature 023).
class IconsGenerateResult extends XcrossEvent {
  const IconsGenerateResult({
    required this.written,
    this.path,
    this.backup,
    this.background,
    this.check,
    this.issues = const [],
  });

  factory IconsGenerateResult.fromJson(Map<String, Object?> json) =>
      IconsGenerateResult(
        path: _string(json['path']),
        written: [
          if (json['written'] case final List<Object?> names)
            for (final name in names) '$name',
        ],
        backup: _string(json['backup']),
        background: _string(json['background']),
        check: json['check'] is Map
            ? IconsCheckReport.fromJson(_map(json['check']))
            : null,
        issues: [
          for (final issue in _maps(json['issues'])) AssetIssue.fromJson(issue),
        ],
      );

  final List<AssetIssue> issues;
  final String? path;
  final List<String> written;

  /// Where the old set was copied, if there was one.
  final String? backup;
  final String? background;
  final IconsCheckReport? check;
}

/// `project_version`: `xcross project version --json` (feature 022).
class ProjectVersion extends XcrossEvent {
  const ProjectVersion({
    required this.changed,
    this.version,
    this.build,
    this.previous,
  });

  factory ProjectVersion.fromJson(Map<String, Object?> json) => ProjectVersion(
    version: _string(json['version']),
    build: json['build'] is int ? json['build']! as int : null,
    previous: _string(json['previous']),
    changed: json['changed'] == true,
  );

  /// `1.2.3`; null when the pubspec has no version.
  final String? version;
  final int? build;

  /// The old `1.2.3+7` when [changed].
  final String? previous;
  final bool changed;
}

/// How one value of the iOS setup check stands (feature 051).
enum InspectStatus {
  ok,
  info,
  warning,
  error;

  static InspectStatus parse(Object? value) => switch (value) {
    'error' => InspectStatus.error,
    'warning' => InspectStatus.warning,
    'info' => InspectStatus.info,
    _ => InspectStatus.ok,
  };
}

/// One row of `project_inspect`.
class InspectRow {
  const InspectRow({
    required this.id,
    required this.label,
    required this.status,
    this.value,
    this.message,
    this.path,
    this.secret = false,
    this.code,
  });

  factory InspectRow.fromJson(Map<String, Object?> json) => InspectRow(
    id: _string(json['id']) ?? '',
    label: _string(json['label']) ?? '',
    value: _string(json['value']),
    status: InspectStatus.parse(json['status']),
    message: _string(json['message']),
    path: _string(json['path']),
    secret: json['secret'] == true,
    code: _string(json['code']),
  );

  final String id;
  final String label;
  final String? value;
  final InspectStatus status;
  final String? message;

  /// Project-relative file the value came from.
  final String? path;

  /// An API key or token: shown hidden.
  final bool secret;

  /// A stable problem code (`firebase.bundle_mismatch`, â€¦).
  final String? code;
}

class InspectSection {
  const InspectSection(this.id, this.title, this.rows);

  factory InspectSection.fromJson(Map<String, Object?> json) => InspectSection(
    _string(json['id']) ?? '',
    _string(json['title']) ?? '',
    [for (final row in _maps(json['items'])) InspectRow.fromJson(row)],
  );

  final String id;
  final String title;
  final List<InspectRow> rows;
}

/// `project_inspect`: `xcross project inspect --json` (feature 051).
class ProjectInspectReport extends XcrossEvent {
  const ProjectInspectReport({
    this.sections = const [],
    this.bundleId,
    this.teamId,
    this.version,
    this.build,
  });

  factory ProjectInspectReport.fromJson(Map<String, Object?> json) =>
      ProjectInspectReport(
        bundleId: _string(json['bundleId']),
        teamId: _string(json['teamId']),
        version: _string(json['version']),
        build: json['build'] is int ? json['build']! as int : null,
        sections: [
          for (final group in _maps(json['groups']))
            InspectSection.fromJson(group),
        ],
      );

  final List<InspectSection> sections;
  final String? bundleId;
  final String? teamId;
  final String? version;
  final int? build;
}

/// `project_bundle_id_change` and `project_firebase_import`: a fix that
/// rewrote project files (feature 051).
class ProjectFilesChange extends XcrossEvent {
  const ProjectFilesChange({
    required this.dryRun,
    this.files = const [],
    this.notes = const [],
    this.bundleId,
    this.previous,
    this.appId,
  });

  factory ProjectFilesChange.fromJson(Map<String, Object?> json) =>
      ProjectFilesChange(
        dryRun: json['dryRun'] == true,
        bundleId: _string(json['bundleId']),
        previous: _string(json['previous']),
        appId: _string(json['appId']),
        files: [
          for (final file in _maps(json['files']))
            (
              path: _string(file['path']) ?? '',
              changes: file['changes'] is int ? file['changes']! as int : 0,
            ),
        ],
        notes: [
          for (final note
              in json['notes'] is List
                  ? json['notes']! as List
                  : const <Object?>[])
            if (note is String) note,
        ],
      );

  final bool dryRun;
  final List<({String path, int changes})> files;
  final List<String> notes;
  final String? bundleId;
  final String? previous;

  /// The Firebase iOS app, for an import.
  final String? appId;
}

/// `appstore_app`: `xcross appstore app --json` (features 021, 051).
class AppStoreApp extends XcrossEvent {
  const AppStoreApp({
    required this.found,
    this.id,
    this.name,
    this.bundleId,
    this.newAppUrl,
  });

  factory AppStoreApp.fromJson(Map<String, Object?> json) => AppStoreApp(
    found: json['found'] == true,
    id: _string(json['id']),
    name: _string(json['name']),
    bundleId: _string(json['bundleId']),
    newAppUrl: _string(json['newAppUrl']),
  );

  final bool found;

  /// The Apple ID of the app (`6745820569`).
  final String? id;
  final String? name;
  final String? bundleId;

  /// Where to create the app when it is not [found].
  final String? newAppUrl;
}

/// A problem an icon or splash command reported (feature 024).
class AssetIssue {
  const AssetIssue(this.code, this.severity, this.message, this.hint);

  factory AssetIssue.fromJson(Map<String, Object?> json) => AssetIssue(
    _string(json['code']) ?? '',
    _string(json['severity']) ?? 'warning',
    _string(json['message']) ?? '',
    _string(json['hint']) ?? '',
  );

  final String code;
  final String severity;
  final String message;
  final String hint;
}

/// `icons_preview`: the images `xcross icons preview --serve` drew for a
/// request (feature 024).
class IconsPreview extends XcrossEvent {
  const IconsPreview({this.seq, this.paths = const {}, this.error});

  factory IconsPreview.fromJson(Map<String, Object?> json) => IconsPreview(
    seq: json['seq'] is int ? json['seq']! as int : null,
    paths: {
      if (json['paths'] case final Map<String, Object?> paths)
        for (final MapEntry(:key, :value) in paths.entries)
          if (value is String) key: value,
    },
    error: _string(json['error']),
  );

  final int? seq;

  /// `full`, `adaptive`, `maskable`, `silhouette`, `banner`, or for a splash
  /// `logo`, `android12`, `darkLogo`, `darkAndroid12`, `branding`.
  final Map<String, String> paths;
  final String? error;
}

/// `splash_check`: `xcross splash check --json` (feature 024).
class SplashCheckReport extends XcrossEvent {
  const SplashCheckReport({
    this.issues = const [],
    this.errors = 0,
    this.ios,
    this.android,
  });

  factory SplashCheckReport.fromJson(Map<String, Object?> json) =>
      SplashCheckReport(
        issues: [
          for (final issue in _maps(json['issues'])) AssetIssue.fromJson(issue),
        ],
        errors: json['errors'] is int ? json['errors']! as int : 0,
        ios: json['ios'] is Map
            ? SplashPlatformStatus.fromJson(_map(json['ios']))
            : null,
        android: json['android'] is Map
            ? SplashPlatformStatus.fromJson(_map(json['android']))
            : null,
      );

  final List<AssetIssue> issues;
  final int errors;
  final SplashPlatformStatus? ios;
  final SplashPlatformStatus? android;
}

/// One platform's splash, as a project holds it (feature 026).
class SplashPlatformStatus {
  const SplashPlatformStatus({this.background, this.darkBackground, this.logo});

  factory SplashPlatformStatus.fromJson(Map<String, Object?> json) =>
      SplashPlatformStatus(
        background: _string(json['background']),
        darkBackground: _string(json['darkBackground']),
        logo: _string(json['logo']),
      );

  /// `#RRGGBB`.
  final String? background;
  final String? darkBackground;

  /// The image set (iOS) or drawable (Android) with the logo.
  final String? logo;
}

/// `auth_status`: `xcross auth status --json` (feature 026).
class AuthStatusReport extends XcrossEvent {
  const AuthStatusReport({
    this.deviceBuilds,
    this.appStoreBuilds,
    this.appleId,
    this.apiKey,
  });

  factory AuthStatusReport.fromJson(Map<String, Object?> json) =>
      AuthStatusReport(
        deviceBuilds: _string(json['deviceBuilds']),
        appStoreBuilds: _string(json['appStoreBuilds']),
        appleId: json['appleId'] is Map
            ? SavedAppleId.fromJson(_map(json['appleId']))
            : null,
        apiKey: json['apiKey'] is Map
            ? SavedApiKey.fromJson(_map(json['apiKey']))
            : null,
      );

  /// `apple-id`, `api-key` or null.
  final String? deviceBuilds;

  /// `api-key` or null.
  final String? appStoreBuilds;
  final SavedAppleId? appleId;
  final SavedApiKey? apiKey;
}

/// `asc_account`: `xcross auth account --json` (feature 031). What Apple says
/// about the account behind a key; the company name is not available.
class AccountDetailsReport extends XcrossEvent {
  const AccountDetailsReport({this.holderName, this.teamId, this.problem});

  factory AccountDetailsReport.fromJson(Map<String, Object?> json) =>
      AccountDetailsReport(
        holderName: _string(json['holderName']),
        teamId: _string(json['teamId']),
        problem: _string(json['problem']),
      );

  final String? holderName;
  final String? teamId;

  /// Why the holder could not be read.
  final String? problem;
}

/// `ios_prepare`: `xcross ios prepare --json` (feature 032).
class IosPrepareReport extends XcrossEvent {
  const IosPrepareReport({
    this.ready = false,
    this.steps = const [],
    this.plugins = const [],
    this.bundleId,
    this.deploymentTarget,
  });

  factory IosPrepareReport.fromJson(Map<String, Object?> json) =>
      IosPrepareReport(
        ready: json['ready'] == true,
        steps: [
          for (final step in _maps(json['steps']))
            PrepareStepInfo(
              id: _string(step['id']) ?? '',
              title: _string(step['title']) ?? '',
              state: _string(step['state']) ?? 'ok',
              detail: _string(step['detail']) ?? '',
              hint: _string(step['hint']),
            ),
        ],
        plugins: [
          for (final plugin in _maps(json['plugins']))
            PreparedPluginInfo(
              name: _string(plugin['name']) ?? '',
              version: _string(plugin['version']),
              kind: _string(plugin['kind']),
              state: _string(plugin['state']) ?? 'ready',
              detail: _string(plugin['detail']) ?? '',
            ),
        ],
        bundleId: _string(json['bundleId']),
        deploymentTarget: _string(json['deploymentTarget']),
      );

  /// No blocker (a plugin left out does not block).
  final bool ready;
  final List<PrepareStepInfo> steps;
  final List<PreparedPluginInfo> plugins;
  final String? bundleId;
  final String? deploymentTarget;

  List<PreparedPluginInfo> get leftOut => [
    for (final plugin in plugins)
      if (plugin.state == 'left_out') plugin,
  ];
}

/// One step of `ios prepare`: `ok`, `warning` or `failed`.
class PrepareStepInfo {
  const PrepareStepInfo({
    required this.id,
    required this.title,
    required this.state,
    required this.detail,
    this.hint,
  });

  final String id;
  final String title;
  final String state;
  final String detail;
  final String? hint;
}

/// What a build does with one plugin: `ready`, `drafted`, `left_out` or
/// `attention`.
class PreparedPluginInfo {
  const PreparedPluginInfo({
    required this.name,
    required this.state,
    required this.detail,
    this.version,
    this.kind,
  });

  final String name;
  final String? version;
  final String? kind;
  final String state;
  final String detail;
}

/// The saved Apple ID session, without its token.
class SavedAppleId {
  const SavedAppleId({
    this.email,
    this.teamId,
    this.anisetteUrl,
    this.expires,
    this.expired = false,
    this.problem,
  });

  factory SavedAppleId.fromJson(Map<String, Object?> json) => SavedAppleId(
    email: _string(json['email']),
    teamId: _string(json['teamId']),
    anisetteUrl: _string(json['anisetteUrl']),
    expires: DateTime.tryParse(_string(json['expires']) ?? ''),
    expired: json['expired'] == true,
    problem: _string(json['problem']),
  );

  final String? email;
  final String? teamId;
  final String? anisetteUrl;
  final DateTime? expires;
  final bool expired;

  /// Why the session could not be read; the other fields are then empty.
  final String? problem;
}

/// The saved App Store Connect API key, without its contents.
class SavedApiKey {
  const SavedApiKey({
    this.keyType,
    this.issuerId,
    this.keyId,
    this.privateKeyPath,
    this.privateKeyFound = false,
    this.problem,
  });

  factory SavedApiKey.fromJson(Map<String, Object?> json) => SavedApiKey(
    keyType: _string(json['keyType']),
    issuerId: _string(json['issuerId']),
    keyId: _string(json['keyId']),
    privateKeyPath: _string(json['privateKeyPath']),
    privateKeyFound: json['privateKeyFound'] == true,
    problem: _string(json['problem']),
  );

  /// `team` or `individual`.
  final String? keyType;
  final String? issuerId;
  final String? keyId;
  final String? privateKeyPath;
  final bool privateKeyFound;

  /// Why the key could not be read; the other fields are then empty.
  final String? problem;

  bool get isIndividual => keyType == 'individual';
}

/// `splash_generate`: `xcross splash generate --json` (feature 024).
class SplashGenerateResult extends XcrossEvent {
  const SplashGenerateResult({
    required this.written,
    this.path,
    this.backup,
    this.removed = const [],
    this.issues = const [],
  });

  factory SplashGenerateResult.fromJson(Map<String, Object?> json) {
    final check = json['check'];
    return SplashGenerateResult(
      path: _string(json['path']),
      backup: _string(json['backup']),
      written: [
        if (json['written'] case final List<Object?> names)
          for (final name in names) '$name',
      ],
      removed: [
        if (json['removed'] case final List<Object?> names)
          for (final name in names) '$name',
      ],
      issues: [
        for (final issue in _maps(json['issues'])) AssetIssue.fromJson(issue),
        if (check is Map)
          for (final issue in _maps(_map(check)['issues']))
            AssetIssue.fromJson(issue),
      ],
    );
  }

  final String? path;
  final String? backup;
  final List<String> written;

  /// Files of an old image set that hid the background colour.
  final List<String> removed;
  final List<AssetIssue> issues;
}
