import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../licence/key_store.dart';
import '../workbench/ide_settings.dart';
import '../workbench/tool_launcher.dart';

/// One project environment variable (spec 044 §3.5).
class EnvVar {
  const EnvVar(this.name, this.value, {this.secret = false});

  final String name;
  final String value;

  /// Stored with the OS protection (DPAPI) and hidden in output and logs.
  final bool secret;

  Map<String, Object?> toJson() => {
    'name': name,
    if (!secret) 'value': value,
    'secret': secret,
  };
}

/// Where a tool was found, for the Environment page.
class ToolLocation {
  const ToolLocation(this.path, this.source);
  final String path;

  /// "Settings", "FLUTTER_ROOT", "PATH", "default location".
  final String source;
}

/// The SDKs and tools the IDE runs, and each project's environment
/// variables (spec 044 §3.5). Nothing is bundled: the Flutter SDK, Dart, the
/// analysis server and git come from this PC (D7).
class EnvironmentService extends ChangeNotifier {
  EnvironmentService({
    required this.settings,
    this.launcher,
    this.configDirectory,
    this._secretStore,
    Map<String, String>? processEnvironment,
    this._xcrossExecutable,
    bool Function(String path)? exists,
  }) : _processEnvironment = processEnvironment ?? Platform.environment,
       _exists = exists ?? ((path) => File(path).existsSync());

  final IdeSettings settings;
  final ToolLauncher? launcher;
  final String? configDirectory;
  final LicenceKeyStore? _secretStore;
  final Map<String, String> _processEnvironment;
  final String? Function()? _xcrossExecutable;
  final bool Function(String path) _exists;

  bool get _windows => Platform.isWindows;

  /// Project variables (non-secret values) by project key.
  Map<String, List<EnvVar>> _variables = {};

  /// Secret values by project key and name, from the OS store.
  Map<String, Map<String, String>> _secrets = {};
  bool _loaded = false;

  String? _env(String name) {
    for (final entry in _processEnvironment.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
    }
    return null;
  }

  List<String> get _pathDirs => (_env('PATH') ?? '')
      .split(_windows ? ';' : ':')
      .where((d) => d.trim().isNotEmpty)
      .toList();

  String? _onPath(List<String> names) {
    for (final dir in _pathDirs) {
      for (final name in names) {
        final candidate = p.join(dir, name);
        if (_exists(candidate)) return candidate;
      }
    }
    return null;
  }

  String _flutterScript(String root) =>
      p.join(root, 'bin', _windows ? 'flutter.bat' : 'flutter');

  bool _isFlutterRoot(String root) => _exists(_flutterScript(root));

  /// The Flutter SDK: Settings, then `FLUTTER_ROOT`, then `flutter` on PATH.
  ToolLocation? get flutterRoot {
    final chosen = settings.flutterSdk;
    if (chosen != null && chosen.isNotEmpty && _isFlutterRoot(chosen)) {
      return ToolLocation(chosen, 'Settings');
    }
    final fromEnv = _env('FLUTTER_ROOT');
    if (fromEnv != null && _isFlutterRoot(fromEnv)) {
      return ToolLocation(fromEnv, 'FLUTTER_ROOT');
    }
    final script = _onPath(_windows ? ['flutter.bat'] : ['flutter']);
    if (script != null) {
      return ToolLocation(p.dirname(p.dirname(script)), 'PATH');
    }
    return null;
  }

  /// `flutter.bat` (Windows) or `flutter` of [flutterRoot].
  String? get flutterCommand {
    final root = flutterRoot;
    return root == null ? null : _flutterScript(root.path);
  }

  /// The Dart SDK inside the Flutter SDK, else `dart` on PATH.
  String? get dartExecutable {
    final root = flutterRoot;
    if (root != null) {
      final dart = p.join(
        root.path,
        'bin',
        'cache',
        'dart-sdk',
        'bin',
        _windows ? 'dart.exe' : 'dart',
      );
      if (_exists(dart)) return dart;
    }
    return _onPath(_windows ? ['dart.exe'] : ['dart']);
  }

  /// git: Settings, then PATH, then Git for Windows' default folder.
  ToolLocation? get git {
    final chosen = settings.gitExecutable;
    if (chosen != null && chosen.isNotEmpty && _exists(chosen)) {
      return ToolLocation(chosen, 'Settings');
    }
    final onPath = _onPath(_windows ? ['git.exe'] : ['git']);
    if (onPath != null) return ToolLocation(onPath, 'PATH');
    if (_windows) {
      for (final base in [
        _env('ProgramFiles') ?? r'C:\Program Files',
        _env('LOCALAPPDATA') == null
            ? null
            : p.join(_env('LOCALAPPDATA')!, 'Programs'),
      ]) {
        if (base == null) continue;
        final candidate = p.join(base, 'Git', 'cmd', 'git.exe');
        if (_exists(candidate)) {
          return ToolLocation(candidate, 'default location');
        }
      }
    }
    return null;
  }

  /// Git Bash, next to git.
  String? get gitBash {
    final gitPath = git?.path;
    if (gitPath == null || !_windows) return null;
    final gitRoot = p.dirname(p.dirname(gitPath));
    final bash = p.join(gitRoot, 'bin', 'bash.exe');
    return _exists(bash) ? bash : null;
  }

  /// VS Code's command-line launcher, when installed.
  String? get vsCode => _onPath(_windows ? ['code.cmd', 'code.exe'] : ['code']);

  /// Android Studio, when installed in its usual folders.
  String? get androidStudio {
    if (!_windows) return _onPath(['studio.sh', 'studio']);
    for (final base in [
      _env('ProgramFiles') ?? r'C:\Program Files',
      if (_env('LOCALAPPDATA') case final local?) p.join(local, 'Programs'),
    ]) {
      final exe = p.join(
        base,
        'Android',
        'Android Studio',
        'bin',
        'studio64.exe',
      );
      if (_exists(exe)) return exe;
      final other = p.join(base, 'Android Studio', 'bin', 'studio64.exe');
      if (_exists(other)) return other;
    }
    return _onPath(['studio64.exe']);
  }

  /// The xcross engine the app uses, when it is a file.
  String? get xcross {
    final path = _xcrossExecutable?.call();
    if (path == null || !p.isAbsolute(path) || !_exists(path)) return null;
    return path;
  }

  /// The environment for a terminal, task or tool in [projectRoot]: this
  /// PC's variables, PATH starting with the SDKs, and the project's own
  /// variables (secret values included: they are given to the process only).
  Map<String, String> buildEnvironment({String? projectRoot}) {
    final env = <String, String>{..._processEnvironment};
    final pathKey = env.keys.firstWhere(
      (k) => k.toLowerCase() == 'path',
      orElse: () => 'PATH',
    );
    final front = <String>[];
    final root = flutterRoot?.path;
    if (root != null) {
      front.add(p.join(root, 'bin'));
      front.add(p.join(root, 'bin', 'cache', 'dart-sdk', 'bin'));
      env['FLUTTER_ROOT'] = root;
    }
    final engine = xcross;
    if (engine != null) front.add(p.dirname(engine));
    final separator = _windows ? ';' : ':';
    env[pathKey] = [...front, ?env[pathKey]].join(separator);
    if (projectRoot != null) {
      for (final variable in variablesOf(projectRoot)) {
        final value = variable.secret
            ? (_secrets[IdeSettings.projectKey(projectRoot)]?[variable.name])
            : variable.value;
        if (value != null) env[variable.name] = value;
      }
    }
    return env;
  }

  /// Only the project's own variables, secret values included (for xcross
  /// jobs, whose launcher reads the rest of the environment fresh).
  Map<String, String> projectEnvironment(String projectRoot) => {
    for (final variable in variablesOf(projectRoot))
      variable.name: ?(variable.secret
          ? (_secrets[IdeSettings.projectKey(projectRoot)]?[variable.name])
          : variable.value),
  };

  /// The project's variables (secret ones with an empty value).
  List<EnvVar> variablesOf(String projectRoot) =>
      _variables[IdeSettings.projectKey(projectRoot)] ?? const [];

  /// The secret values of [projectRoot], for hiding them in output.
  List<String> secretValues(String projectRoot) => [
    for (final value
        in (_secrets[IdeSettings.projectKey(projectRoot)] ?? const {}).values)
      if (value.length >= 4) value,
  ];

  /// The value of a secret variable (to edit it in Settings).
  String? secretValue(String projectRoot, String name) =>
      _secrets[IdeSettings.projectKey(projectRoot)]?[name];

  File? get _variablesFile => configDirectory == null
      ? null
      : File(p.join(configDirectory!, 'ide-environment.json'));

  /// Loads saved variables and secrets (once).
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = _variablesFile;
      if (file != null && await file.exists()) {
        final json = jsonDecode(await file.readAsString());
        if (json is Map) {
          _variables = {
            for (final entry in json.entries)
              if (entry.key is String && entry.value is List)
                entry.key as String: [
                  for (final item in entry.value as List)
                    if (item is Map && item['name'] is String)
                      EnvVar(
                        item['name'] as String,
                        item['value'] is String ? item['value'] as String : '',
                        secret: item['secret'] == true,
                      ),
                ],
          };
        }
      }
      final secretText = await _secretStore?.read();
      if (secretText != null && secretText.isNotEmpty) {
        final json = jsonDecode(secretText);
        if (json is Map) {
          _secrets = {
            for (final entry in json.entries)
              if (entry.key is String && entry.value is Map)
                entry.key as String: {
                  for (final s in (entry.value as Map).entries)
                    if (s.key is String && s.value is String)
                      s.key as String: s.value as String,
                },
          };
        }
      }
    } on Object {
      // Start empty; saving rewrites the files.
    }
    notifyListeners();
  }

  /// Replaces the project's variables. Secret values go to the OS store.
  Future<bool> setVariables(String projectRoot, List<EnvVar> variables) async {
    final key = IdeSettings.projectKey(projectRoot);
    _variables[key] = [
      for (final v in variables)
        EnvVar(v.name, v.secret ? '' : v.value, secret: v.secret),
    ];
    _secrets[key] = {
      for (final v in variables)
        if (v.secret) v.name: v.value,
    };
    notifyListeners();
    var ok = true;
    try {
      final file = _variablesFile;
      if (file != null) {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            for (final entry in _variables.entries)
              entry.key: [for (final v in entry.value) v.toJson()],
          }),
        );
      }
      final store = _secretStore;
      if (store != null) ok = await store.write(jsonEncode(_secrets));
    } on Object {
      ok = false;
    }
    return ok;
  }

  /// The first line of `<tool> --version`, or `null`.
  Future<String?> versionOf(String executable) async {
    final run = launcher;
    if (run == null) return null;
    final result = await run.run(executable, const [
      '--version',
    ], timeout: const Duration(seconds: 60));
    if (!result.ok) return null;
    final line = result.stdout.trim().split('\n').firstOrNull?.trim();
    return line == null || line.isEmpty ? null : line;
  }

  /// Settings changed (an SDK or git path).
  void refresh() => notifyListeners();
}
