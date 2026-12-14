import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../workspace/local_history.dart' show stableHash;

enum RunMode { debug, profile, release }

/// What Run starts (spec 044 §3.5): the entry file, flavor, mode, defines
/// and extra arguments. Shared configurations live in the project
/// (`.studio/run.json`) and can be committed; private ones stay in Studio's
/// settings folder.
class RunConfiguration {
  const RunConfiguration({
    required this.name,
    this.target = 'lib/main.dart',
    this.flavor,
    this.mode = RunMode.debug,
    this.dartDefines = const {},
    this.dartDefineFiles = const [],
    this.extraArgs = const [],
    this.shared = true,
  });

  factory RunConfiguration.fromJson(
    Map<String, Object?> json, {
    required bool shared,
  }) {
    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    List<String> strings(String key) => [
      for (final item in (json[key] is List ? json[key] as List : const []))
        if (item is String) item,
    ];
    return RunConfiguration(
      name: text('name') ?? 'main.dart',
      target: text('target') ?? 'lib/main.dart',
      flavor: (text('flavor') ?? '').isEmpty ? null : text('flavor'),
      mode:
          RunMode.values.where((m) => m.name == text('mode')).firstOrNull ??
          RunMode.debug,
      dartDefines: {
        for (final e
            in (json['dartDefines'] is Map
                    ? json['dartDefines'] as Map
                    : const {})
                .entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      },
      dartDefineFiles: strings('dartDefineFiles'),
      extraArgs: strings('extraArgs'),
      shared: shared,
    );
  }

  final String name;
  final String target;
  final String? flavor;
  final RunMode mode;
  final Map<String, String> dartDefines;
  final List<String> dartDefineFiles;
  final List<String> extraArgs;
  final bool shared;

  Map<String, Object?> toJson() => {
    'name': name,
    'target': target,
    if (flavor != null) 'flavor': flavor,
    'mode': mode.name,
    if (dartDefines.isNotEmpty) 'dartDefines': dartDefines,
    if (dartDefineFiles.isNotEmpty) 'dartDefineFiles': dartDefineFiles,
    if (extraArgs.isNotEmpty) 'extraArgs': extraArgs,
  };

  /// The arguments added after `flutter run` / `flutter build`.
  List<String> flutterArgs({bool includeMode = false}) => [
    if (includeMode) '--${mode.name}',
    if (target != 'lib/main.dart') ...['-t', target],
    if (flavor != null) ...['--flavor', flavor!],
    for (final e in dartDefines.entries) '--dart-define=${e.key}=${e.value}',
    for (final file in dartDefineFiles) '--dart-define-from-file=$file',
    ...extraArgs,
  ];

  RunConfiguration copyWith({
    String? name,
    String? target,
    String? flavor,
    bool clearFlavor = false,
    RunMode? mode,
    Map<String, String>? dartDefines,
    List<String>? dartDefineFiles,
    List<String>? extraArgs,
    bool? shared,
  }) => RunConfiguration(
    name: name ?? this.name,
    target: target ?? this.target,
    flavor: clearFlavor ? null : (flavor ?? this.flavor),
    mode: mode ?? this.mode,
    dartDefines: dartDefines ?? this.dartDefines,
    dartDefineFiles: dartDefineFiles ?? this.dartDefineFiles,
    extraArgs: extraArgs ?? this.extraArgs,
    shared: shared ?? this.shared,
  );
}

/// Splits a command line into arguments (double quotes group words).
List<String> splitArguments(String text) {
  final args = <String>[];
  final current = StringBuffer();
  var quoted = false;
  var any = false;
  for (final ch in text.split('')) {
    if (ch == '"') {
      quoted = !quoted;
      any = true;
    } else if (ch == ' ' && !quoted) {
      if (any) args.add(current.toString());
      current.clear();
      any = false;
    } else {
      current.write(ch);
      any = true;
    }
  }
  if (any) args.add(current.toString());
  return args;
}

/// The project's run configurations and the selected one.
class RunConfigStore extends ChangeNotifier {
  RunConfigStore({required this.root, this.configDirectory});

  final String root;
  final String? configDirectory;

  List<RunConfiguration> configurations = [];
  String? _selected;

  RunConfiguration? get selected =>
      configurations.where((c) => c.name == _selected).firstOrNull ??
      configurations.firstOrNull;

  File get _sharedFile => File(p.join(root, '.studio', 'run.json'));

  File? get _privateFile => configDirectory == null
      ? null
      : File(
          p.join(
            configDirectory!,
            'ide-run',
            '${stableHash(root.toLowerCase())}.json',
          ),
        );

  Future<void> load() async {
    final list = <RunConfiguration>[];
    String? selected;
    Future<void> read(File? file, {required bool shared}) async {
      if (file == null || !await file.exists()) return;
      try {
        final json = jsonDecode(await file.readAsString());
        final items = json is Map ? json['configurations'] : null;
        if (items is List) {
          for (final item in items) {
            if (item is Map) {
              list.add(
                RunConfiguration.fromJson(
                  item.cast<String, Object?>(),
                  shared: shared,
                ),
              );
            }
          }
        }
        if (!shared && json is Map && json['selected'] is String) {
          selected = json['selected'] as String;
        }
      } on Object {
        // A broken file is ignored (and rewritten on the next change).
      }
    }

    await read(_sharedFile, shared: true);
    await read(_privateFile, shared: false);
    if (list.isEmpty) list.addAll(await detectEntryPoints(root));
    configurations = list;
    _selected = selected;
    notifyListeners();
  }

  /// One configuration per `lib/main*.dart` file.
  static Future<List<RunConfiguration>> detectEntryPoints(String root) async {
    final lib = Directory(p.join(root, 'lib'));
    if (!await lib.exists()) return const [];
    final found = <RunConfiguration>[];
    await for (final entity in lib.list()) {
      final name = p.basename(entity.path);
      if (entity is File && name.startsWith('main') && name.endsWith('.dart')) {
        // Detected entries stay private: nothing is written into the
        // project until the user shares a configuration.
        found.add(
          RunConfiguration(name: name, target: 'lib/$name', shared: false),
        );
      }
    }
    found.sort((a, b) {
      if (a.name == 'main.dart') return -1;
      if (b.name == 'main.dart') return 1;
      return a.name.compareTo(b.name);
    });
    return found;
  }

  void select(String name) {
    _selected = name;
    notifyListeners();
    save(shared: false);
  }

  /// Replaces the configuration named [oldName] (or adds [config]).
  void put(RunConfiguration config, {String? oldName}) {
    final index = configurations.indexWhere(
      (c) => c.name == (oldName ?? config.name),
    );
    if (index >= 0) {
      configurations[index] = config;
    } else {
      configurations.add(config);
    }
    if (_selected == oldName) _selected = config.name;
    notifyListeners();
    save();
  }

  void remove(String name) {
    configurations.removeWhere((c) => c.name == name);
    notifyListeners();
    save();
  }

  /// Writes the private file, and the project's shared file when [shared].
  Future<void> save({bool shared = true}) async {
    try {
      final sharedConfigs = configurations.where((c) => c.shared).toList();
      final file = _sharedFile;
      if (shared && (sharedConfigs.isNotEmpty || await file.exists())) {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'configurations': [for (final c in sharedConfigs) c.toJson()],
          }),
        );
      }
      final private = _privateFile;
      if (private != null) {
        await private.parent.create(recursive: true);
        await private.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'selected': _selected,
            'configurations': [
              for (final c in configurations.where((c) => !c.shared))
                c.toJson(),
            ],
          }),
        );
      }
    } on Object {
      // Best effort; the configurations stay in memory.
    }
  }
}
