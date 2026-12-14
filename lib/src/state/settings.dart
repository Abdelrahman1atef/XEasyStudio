import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../cli/xcross_commands.dart';

/// Theme preference (feature 013).
enum ThemePreference { dark, light, system }

/// Error reports (owner request 2026-11-11): what happens when the app hits a
/// bug or a build or setup fails. The default asks each time; nothing is sent
/// without the user's yes or their "Always send".
enum ReportMode { ask, always, never }

/// What the GUI remembers between runs, in `<config>/settings.json`.
class Settings extends ChangeNotifier {
  Settings({this.file});

  /// `null` keeps settings in memory only (tests).
  final File? file;

  /// The user's choice, saved: the default means "the CLI bundled with the
  /// app, else `xcross` on PATH". Never a path the app found by itself.
  XcrossInvocation invocation = const XcrossInvocation.binary();

  /// The CLI shipped next to this copy of the app, found at start-up; not
  /// saved, so a moved or reinstalled app uses its own.
  String? bundledXcross;

  /// The engine this app installed itself from the public release, under
  /// `<config>/xcross/` (spec 037-B); found at start-up and after an install,
  /// not saved as a path.
  String? managedXcross;

  /// What jobs run: [invocation], with the default resolved to the engine
  /// shipped next to the app ([bundledXcross]) or else the one this app
  /// installed ([managedXcross]).
  XcrossInvocation get effectiveInvocation {
    if (!invocation.isDefault) return invocation;
    final path = bundledXcross ?? managedXcross;
    return path != null ? XcrossInvocation.binary(path) : invocation;
  }

  /// The source checkout used by "Run from source", when chosen.
  String? sourceRepository;
  String? projectPath;
  String? udid;
  String? ddiDirectory;
  String? lastIpa;
  String? logApp;
  DateTime? lastPluginReadinessUpdate;
  bool acceptedNotice = false;
  /// Session only, never saved: do not open the requirements window at launch
  /// (tests and tools set it). An
  /// old settings file's `skipRequirementsAtLaunch` is ignored.
  bool skipRequirementsAtLaunch = false;

  /// The first-run checklist has already been presented on this computer.
  bool requirementsSeen = false;
  ThemePreference theme = ThemePreference.dark;
  bool consoleOpen = true;
  double consoleHeight = 220;

  /// Error reports: ask each time (default), always send, or never send.
  ReportMode reportMode = ReportMode.ask;

  /// "Share anonymous usage statistics" (spec 046 Â§5). On by default; the
  /// closed set of events in `app_events.dart` is the only thing it sends.
  bool shareUsageStats = true;

  /// The Xcode.xip chosen in the wizard.
  String? xcodeXip;

  /// Feature 048: open the Device screen panel when an iPhone connects.
  bool showScreenOnConnect = true;

  /// Feature 048: serials (no dashes, upper case) of the iPhones the user put
  /// in Smooth mode. Any other iPhone found on the Smooth mode driver gets
  /// Apple's driver back by itself.
  Set<String> smoothPhones = {};

  static Future<Settings> load(String directory) async {
    final settings = Settings(file: File(p.join(directory, 'settings.json')));
    try {
      final json = jsonDecode(await settings.file!.readAsString());
      if (json is Map<String, Object?>) settings._read(json);
    } on Object {
      // First run or unreadable file: defaults.
    }
    settings._saved = settings._snapshot();
    return settings;
  }

  void _read(Map<String, Object?> json) {
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    invocation = XcrossInvocation.fromJson(json['invocation']);
    sourceRepository = text('sourceRepository');
    projectPath = text('projectPath');
    udid = text('udid');
    ddiDirectory = text('ddiDirectory');
    lastIpa = text('lastIpa');
    logApp = text('logApp');
    lastPluginReadinessUpdate = DateTime.tryParse(text('lastPluginReadinessUpdate') ?? '');
    acceptedNotice = json['acceptedNotice'] == true;
    requirementsSeen = json['requirementsSeen'] == true;
    theme =
        ThemePreference.values.asNameMap()[text('theme')] ??
        ThemePreference.dark;
    consoleOpen = json['consoleOpen'] != false;
    if (json['consoleHeight'] case final num height) {
      consoleHeight = height.toDouble().clamp(120, 900);
    }
    xcodeXip = text('xcodeXip');
    reportMode =
        ReportMode.values.asNameMap()[text('reportMode')] ?? ReportMode.ask;
    shareUsageStats = json['shareUsageStats'] != false;
    showScreenOnConnect = json['showScreenOnConnect'] != false;
    smoothPhones = {
      if (json['smoothPhones'] case final List<Object?> list)
        for (final item in list)
          if (item is String && item.isNotEmpty) item,
    };
  }

  Map<String, Object?> toJson() => {
    'invocation': invocation.toJson(),
    'sourceRepository': sourceRepository,
    'projectPath': projectPath,
    'udid': udid,
    'ddiDirectory': ddiDirectory,
    'lastIpa': lastIpa,
    'logApp': logApp,
    'lastPluginReadinessUpdate': lastPluginReadinessUpdate?.toIso8601String(),
    'acceptedNotice': acceptedNotice,
    'requirementsSeen': requirementsSeen,
    'theme': theme.name,
    'consoleOpen': consoleOpen,
    'consoleHeight': consoleHeight,
    'xcodeXip': xcodeXip,
    'reportMode': reportMode.name,
    'shareUsageStats': shareUsageStats,
    'showScreenOnConnect': showScreenOnConnect,
    'smoothPhones': smoothPhones.toList()..sort(),
  };

  /// What the file held when this window last read or wrote it.
  Map<String, Object?> _saved = {};

  Map<String, Object?> _snapshot() =>
      jsonDecode(jsonEncode(toJson())) as Map<String, Object?>;

  /// Applies [change], notifies and saves. Only the keys this change moved are
  /// written, on top of what the file holds now, so a second Studio window's
  /// change is never reverted (spec 038, B3).
  Future<void> update(void Function(Settings settings) change) async {
    change(this);
    notifyListeners();
    final target = file;
    if (target == null) return;
    try {
      final now = _snapshot();
      var onDisk = <String, Object?>{};
      try {
        final json = jsonDecode(await target.readAsString());
        if (json is Map<String, Object?>) onDisk = json;
      } on Object {
        // No file yet, or unreadable: write everything.
        onDisk = now;
      }
      final merged = {...onDisk};
      for (final key in now.keys) {
        if (jsonEncode(now[key]) != jsonEncode(_saved[key]) ||
            !merged.containsKey(key)) {
          merged[key] = now[key];
        }
      }
      await target.parent.create(recursive: true);
      await target.writeAsString(
        const JsonEncoder.withIndent('  ').convert(merged),
      );
      _saved = now;
    } on FileSystemException {
      // Settings are a convenience; a read-only profile must not break the app.
    }
  }
}
