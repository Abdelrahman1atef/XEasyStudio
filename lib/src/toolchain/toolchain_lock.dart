import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;

import '../product.dart';

/// Where one tool's installer comes from on one CPU (spec 045).
class ToolDownload {
  const ToolDownload({
    required this.url,
    this.size,
    this.sha256,
    this.signer,
    this.mirrors = const [],
  });

  final String url;

  /// Download size in bytes, when known.
  final int? size;

  /// The file's SHA-256 (lower case hex), when the vendor publishes one.
  final String? sha256;

  /// The Authenticode publisher the file must be signed by, such as
  /// `O=Apple Inc.`, when the vendor signs its installers.
  final String? signer;

  /// Other places that serve the same file (tried in order after [url]).
  final List<String> mirrors;

  /// A download runs only when it can be checked (the lock's rule).
  bool get verifiable => sha256 != null || signer != null;

  static ToolDownload? fromJson(Object? json) {
    if (json is! Map || json['url'] is! String) return null;
    final sha = json['sha256'];
    final signer = json['signer'];
    return ToolDownload(
      url: json['url'] as String,
      size: json['size'] is int ? json['size'] as int : null,
      sha256: sha is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)
          ? sha.toLowerCase()
          : null,
      signer: signer is String && signer.isNotEmpty ? signer : null,
      mirrors: [
        for (final m in json['mirrors'] is List ? json['mirrors'] as List : [])
          if (m is String && m.startsWith('https://')) m,
      ],
    );
  }
}
class ToolPin {
  const ToolPin({
    required this.id,
    required this.name,
    this.version,
    this.sha256,
    this.engine,
    this.detectOnly = false,
    this.pending,
    this.what,
    this.admin = false,
    this.method,
    this.size,
    this.installedSize,
    this.windows = const {},
    this.arguments = const [],
    this.argumentsArm64 = const [],
  });

  final String id;
  final String name;

  /// The exact version Studio uses, or null while it is not decided yet
  /// ([pending] says why) or when the tool is only detected.
  final String? version;
  final String? sha256;
  final String? engine;
  final bool detectOnly;
  final String? pending;

  /// One line for the user: what the tool is for.
  final String? what;

  /// Its installer needs Windows administrator rights.
  final bool admin;

  /// How Studio installs it: `exe`, `msi`, `vsBootstrapper`, `pip`,
  /// `xcrossFlutterSdk`; null for tools Studio does not install.
  final String? method;

  /// Download size in bytes for tools without a [windows] download.
  final int? size;

  /// Disk space after installing, in words (`about 4 GB`).
  final String? installedSize;

  /// The Windows download per CPU (`x64`, `arm64`).
  final Map<String, ToolDownload> windows;

  /// The installer's arguments (silent install).
  final List<String> arguments;

  /// Extra arguments on an ARM64 PC.
  final List<String> argumentsArm64;

  /// The download for this PC's CPU.
  ToolDownload? download({required bool arm64}) =>
      windows[arm64 ? 'arm64' : 'x64'] ?? windows['x64'];

  /// The installer's arguments for this PC's CPU.
  List<String> argumentsFor({required bool arm64}) => [
    ...arguments,
    if (arm64) ...argumentsArm64,
  ];

  static ToolPin? fromJson(String id, Object? json) {
    if (json is! Map) return null;
    String? text(String key) =>
        json[key] is String && (json[key] as String).isNotEmpty
        ? json[key] as String
        : null;
    List<String> strings(String key) => [
      for (final v in json[key] is List ? json[key] as List : const [])
        if (v is String) v,
    ];
    final windows = json['windows'];
    return ToolPin(
      id: id,
      name: text('name') ?? id,
      version: text('version'),
      sha256: text('sha256'),
      engine: text('engine'),
      detectOnly: json['detectOnly'] == true,
      pending: text('pending'),
      what: text('what'),
      admin: json['admin'] == true,
      method: text('method'),
      size: json['size'] is int ? json['size'] as int : null,
      installedSize: text('installedSize'),
      windows: {
        if (windows is Map)
          for (final entry in windows.entries)
            '${entry.key}': ?ToolDownload.fromJson(entry.value),
      },
      arguments: strings('arguments'),
      argumentsArm64: strings('argumentsArm64'),
    );
  }
}

/// The tested version of every tool (spec 038). Nothing else in `lib/` holds
/// a version: code asks the lock.
class ToolchainLock {
  const ToolchainLock(this.pins);

  final Map<String, ToolPin> pins;

  static const assetPath = 'assets/toolchain.lock.json';

  static ToolchainLock parse(String source) {
    final json = jsonDecode(source);
    final tools = json is Map ? json['tools'] : null;
    final pins = <String, ToolPin>{};
    if (tools is Map) {
      for (final entry in tools.entries) {
        final pin = ToolPin.fromJson('${entry.key}', entry.value);
        if (pin != null) pins[pin.id] = pin;
      }
    }
    return ToolchainLock(pins);
  }

  static ToolchainLock? _current;

  /// Loads the bundled lock once, at start-up.
  static Future<ToolchainLock> load() async =>
      _current = parse(await rootBundle.loadString(assetPath));

  /// The lock in use. Tests run from `apps/studio`, so the file is read from
  /// disk when the app did not load it.
  static ToolchainLock get current =>
      _current ??= parse(File(assetPath).readAsStringSync());

  ToolPin? pin(String id) => pins[id];

  /// The pinned version of [id]; an error when the lock has none, so a
  /// missing pin can never turn into a "latest" install.
  String versionOf(String id) {
    final version = pins[id]?.version;
    if (version == null) {
      throw StateError('The toolchain lock has no pinned version for "$id".');
    }
    return version;
  }
}

/// How an installed tool compares with its pin (spec 038, behaviour 2).
enum VersionMatch {
  /// Exactly the pinned version.
  ok,

  /// Installed, but not the pinned version.
  different,

  /// Not installed (or not readable).
  missing,

  /// The lock has no version for this tool yet.
  pending,

  /// Only detected, never pinned.
  detectOnly,
}

class VersionCheck {
  const VersionCheck(this.match, {this.found, this.pinned});

  final VersionMatch match;
  final String? found;
  final String? pinned;
  String? get differentText => match == VersionMatch.different
      ? 'Different version: found $found, $productName uses $pinned'
      : null;
}

/// The first `x.y.z` (with an optional `-suffix`) in a tool's version output,
/// such as "Python 3.14.0", "v6.4.2" or "xcross 2.1.0-xs.1".
String? versionIn(String? output) {
  if (output == null) return null;
  final match = RegExp(r'(\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.]+)?)')
      .firstMatch(output);
  return match?.group(1);
}

/// Compares what [found] (a tool's own version output, or null when it is
/// not installed) says with [pin].
VersionCheck compareToPin(ToolPin pin, String? found) {
  if (pin.detectOnly) {
    return VersionCheck(
      found == null ? VersionMatch.missing : VersionMatch.detectOnly,
      found: versionIn(found) ?? found,
    );
  }
  final pinned = pin.version;
  if (pinned == null) return VersionCheck(VersionMatch.pending, found: found);
  final installed = versionIn(found);
  if (installed == null) {
    return VersionCheck(VersionMatch.missing, pinned: pinned);
  }
  return VersionCheck(
    installed == pinned ? VersionMatch.ok : VersionMatch.different,
    found: installed,
    pinned: pinned,
  );
}
