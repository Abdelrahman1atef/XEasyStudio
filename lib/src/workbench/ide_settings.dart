import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// The developer switch: `--dart-define=STUDIO_IDE=true` opens the IDE
/// workbench whatever the saved layout says (spec 044 §4.2).
const bool ideDefine = bool.fromEnvironment('STUDIO_IDE');

/// Which window layout the app shows.
enum WindowLayout {
  /// The IDE workbench (spec 044).
  ide,

  /// The page-based layout Studio had before spec 044.
  classic,
}

/// Which shortcut set the IDE uses (spec 044 D4).
enum KeymapPreset { androidStudio, vsCode }

/// How "Update project" pulls.
enum PullMode { merge, rebase }

/// IDE settings, kept in their own file (`ide-settings.json`) so the IDE
/// branch never conflicts with `settings.dart` (spec 044 §4.2).
///
/// Values are restored defensively: a wrong type falls back to the default.
class IdeSettings extends ChangeNotifier {
  IdeSettings({this.file, this._layout = WindowLayout.classic});

  /// Where the settings are saved; `null` keeps them in memory (tests).
  final File? file;

  WindowLayout _layout;

  /// The saved layout. [effectiveLayout] also honours the developer switch.
  WindowLayout get layout => _layout;
  set layout(WindowLayout value) {
    if (_layout == value) return;
    _layout = value;
    layoutListenable.value = effectiveLayout;
    _changed();
  }

  /// Changes only when the window layout changes (the app root listens).
  late final ValueNotifier<WindowLayout> layoutListenable = ValueNotifier(
    effectiveLayout,
  );

  WindowLayout get effectiveLayout => ideDefine ? WindowLayout.ide : _layout;

  KeymapPreset keymap = KeymapPreset.androidStudio;

  /// Shortcut changes the user made: action id → shortcut text ("" = none).
  Map<String, String> customShortcuts = {};

  /// Save files when the window loses focus (Android Studio's default).
  bool autoSave = true;
  bool formatOnSave = false;
  bool wordWrap = false;
  double editorFontSize = 13;

  /// Days a local-history snapshot is kept.
  int localHistoryDays = 14;

  /// Most recent first.
  List<String> recentProjects = [];

  /// Project roots the user trusted (spec 044 §4.4).
  List<String> trustedProjects = [];

  /// A Flutter SDK folder chosen in Settings → Environment.
  String? flutterSdk;

  /// A git executable chosen in Settings → Environment.
  String? gitExecutable;

  /// The terminal's default shell profile id.
  String terminalShell = 'powershell';

  /// The Retro CRT look for the terminal (phosphor colours, glow, flicker).
  /// Off by default: the terminal uses the IDE theme's colours.
  bool terminalCrt = false;

  /// The CRT phosphor colour: `green` or `amber`.
  String terminalPhosphor = 'green';

  /// Scanlines over the CRT terminal.
  bool terminalScanlines = true;

  /// Studio's prompt, command marks, typing colours, suggestions and aliases
  /// in new terminals (the user's own profile files are never changed).
  bool terminalShellIntegration = true;

  /// The user's quick commands: `{label, command}` maps.
  List<Map<String, String>> terminalCommands = [];

  PullMode pullMode = PullMode.merge;

  /// Recent commit messages, most recent first.
  List<String> commitMessages = [];

  /// Workbench layout per project root (opaque to this class).
  Map<String, Object?> workbenchLayouts = {};

  /// Open editor tabs per project root (opaque to this class).
  Map<String, Object?> openFiles = {};

  /// Global external tools (opaque JSON list, owned by `src/run`).
  List<Object?> externalTools = [];

  Timer? _saveTimer;

  static const _maxRecent = 12;

  static Future<IdeSettings> load(
    String directory, {
    // Classic pages until the user picks the IDE workbench (then the saved
    // choice wins).
    WindowLayout defaultLayout = WindowLayout.classic,
  }) async {
    final settings = IdeSettings(
      file: File(p.join(directory, 'ide-settings.json')),
      layout: defaultLayout,
    );
    try {
      final file = settings.file!;
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString());
        if (json is Map<String, Object?>) settings._read(json);
      }
    } on Object {
      // A broken file starts from the defaults; it is rewritten on change.
    }
    return settings;
  }

  void _read(Map<String, Object?> json) {
    T? pick<T>(String key) => json[key] is T ? json[key] as T : null;
    List<String> strings(String key) => [
      for (final item in pick<List<Object?>>(key) ?? const [])
        if (item is String) item,
    ];
    _layout = switch (pick<String>('layout')) {
      'ide' => WindowLayout.ide,
      'classic' => WindowLayout.classic,
      _ => _layout,
    };
    layoutListenable.value = effectiveLayout;
    keymap = pick<String>('keymap') == 'vsCode'
        ? KeymapPreset.vsCode
        : KeymapPreset.androidStudio;
    customShortcuts = {
      for (final entry
          in (pick<Map<String, Object?>>('customShortcuts') ?? const {})
              .entries)
        if (entry.value is String) entry.key: entry.value! as String,
    };
    autoSave = pick<bool>('autoSave') ?? autoSave;
    formatOnSave = pick<bool>('formatOnSave') ?? formatOnSave;
    wordWrap = pick<bool>('wordWrap') ?? wordWrap;
    final size = pick<num>('editorFontSize');
    if (size != null && size.isFinite) {
      editorFontSize = size.toDouble().clamp(9, 32).toDouble();
    }
    final days = pick<num>('localHistoryDays');
    if (days != null && days.isFinite) {
      localHistoryDays = days.toInt().clamp(1, 365);
    }
    recentProjects = strings('recentProjects').take(_maxRecent).toList();
    trustedProjects = strings('trustedProjects');
    flutterSdk = pick<String>('flutterSdk');
    gitExecutable = pick<String>('gitExecutable');
    terminalShell = pick<String>('terminalShell') ?? terminalShell;
    // A new key: test builds saved 'terminalCrt' = true when CRT was the
    // default; only a choice made since it became opt-in counts.
    terminalCrt = pick<bool>('terminalCrtStyle') ?? terminalCrt;
    terminalPhosphor = switch (pick<String>('terminalPhosphor')) {
      'amber' => 'amber',
      'green' => 'green',
      _ => terminalPhosphor,
    };
    terminalScanlines = pick<bool>('terminalScanlines') ?? terminalScanlines;
    terminalShellIntegration =
        pick<bool>('terminalShellIntegration') ?? terminalShellIntegration;
    terminalCommands = [
      for (final item
          in pick<List<Object?>>('terminalCommands') ?? const <Object?>[])
        if (item is Map &&
            item['label'] is String &&
            item['command'] is String &&
            (item['command'] as String).trim().isNotEmpty)
          {
            'label': item['label'] as String,
            'command': item['command'] as String,
          },
    ];
    pullMode = pick<String>('pullMode') == 'rebase'
        ? PullMode.rebase
        : PullMode.merge;
    commitMessages = strings('commitMessages').take(20).toList();
    workbenchLayouts = pick<Map<String, Object?>>('workbenchLayouts') ?? {};
    openFiles = pick<Map<String, Object?>>('openFiles') ?? {};
    externalTools = pick<List<Object?>>('externalTools') ?? [];
  }

  Map<String, Object?> toJson() => {
    'layout': _layout.name,
    'keymap': keymap.name,
    'customShortcuts': customShortcuts,
    'autoSave': autoSave,
    'formatOnSave': formatOnSave,
    'wordWrap': wordWrap,
    'editorFontSize': editorFontSize,
    'localHistoryDays': localHistoryDays,
    'recentProjects': recentProjects,
    'trustedProjects': trustedProjects,
    'flutterSdk': flutterSdk,
    'gitExecutable': gitExecutable,
    'terminalShell': terminalShell,
    'terminalCrtStyle': terminalCrt,
    'terminalPhosphor': terminalPhosphor,
    'terminalScanlines': terminalScanlines,
    'terminalShellIntegration': terminalShellIntegration,
    'terminalCommands': terminalCommands,
    'pullMode': pullMode.name,
    'commitMessages': commitMessages,
    'workbenchLayouts': workbenchLayouts,
    'openFiles': openFiles,
    'externalTools': externalTools,
  };

  /// Changes several values and saves once.
  void update(void Function(IdeSettings settings) change) {
    change(this);
    _changed();
  }

  /// Puts [root] first in the recent list.
  void rememberProject(String root) {
    final key = _key(root);
    recentProjects = [
      root,
      ...recentProjects.where((r) => _key(r) != key),
    ].take(_maxRecent).toList();
    _changed();
  }

  void forgetProject(String root) {
    final key = _key(root);
    recentProjects = recentProjects.where((r) => _key(r) != key).toList();
    _changed();
  }

  bool isTrusted(String root) {
    final key = _key(root);
    return trustedProjects.any((r) => _key(r) == key);
  }

  void trust(String root) {
    if (isTrusted(root)) return;
    trustedProjects = [...trustedProjects, root];
    _changed();
  }

  void rememberCommitMessage(String message) {
    final text = message.trim();
    if (text.isEmpty) return;
    commitMessages = [
      text,
      ...commitMessages.where((m) => m != text),
    ].take(20).toList();
    _changed();
  }

  /// Windows paths compare without case.
  static String _key(String path) =>
      p.normalize(path).toLowerCase().replaceAll('\\', '/');

  /// The key for per-project maps ([workbenchLayouts], [openFiles]).
  static String projectKey(String root) => _key(root);

  void _changed() {
    notifyListeners();
    final target = file;
    if (target == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 300), () => save());
  }

  /// Writes the file now (atomically: a temporary file, then a rename).
  Future<void> save() async {
    _saveTimer?.cancel();
    final target = file;
    if (target == null) return;
    try {
      await target.parent.create(recursive: true);
      final temp = File('${target.path}.tmp');
      await temp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(toJson()),
      );
      await temp.rename(target.path);
    } on Object {
      // Settings are a convenience: a failed write is retried on the next
      // change and never stops the app.
    }
  }

  @override
  void dispose() {
    if (_saveTimer?.isActive ?? false) unawaited(save());
    super.dispose();
  }
}
