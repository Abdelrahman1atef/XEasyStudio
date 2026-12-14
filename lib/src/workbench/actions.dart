import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show IconData;

import 'ide_settings.dart';

/// The ids of the IDE's built-in actions (spec 044 Â§3.9).
abstract final class IdeActionIds {
  // Navigation and search.
  static const searchEverywhere = 'search.everywhere';
  static const findAction = 'search.action';
  static const goToFile = 'navigate.file';
  static const goToSymbol = 'navigate.symbol';
  static const recentFiles = 'navigate.recentFiles';
  static const recentLocations = 'navigate.recentLocations';
  static const navigateBack = 'navigate.back';
  static const navigateForward = 'navigate.forward';
  static const goToLine = 'navigate.line';
  static const fileStructure = 'navigate.fileStructure';

  // Files.
  static const openProject = 'file.openProject';
  static const closeProject = 'file.closeProject';
  static const newFile = 'file.new';
  static const save = 'file.save';
  static const saveAll = 'file.saveAll';
  static const closeTab = 'file.closeTab';
  static const reopenClosedTab = 'file.reopenClosed';
  static const settings = 'file.settings';
  static const localHistory = 'file.localHistory';
  static const revealInExplorer = 'file.reveal';

  // Edit.
  static const find = 'edit.find';
  static const replace = 'edit.replace';
  static const findInFiles = 'edit.findInFiles';
  static const replaceInFiles = 'edit.replaceInFiles';
  static const commentLine = 'edit.commentLine';
  static const duplicateLine = 'edit.duplicateLine';
  static const deleteLine = 'edit.deleteLine';
  static const moveLineUp = 'edit.moveLineUp';
  static const moveLineDown = 'edit.moveLineDown';
  static const splitRight = 'view.splitRight';
  static const splitDown = 'view.splitDown';
  static const unsplit = 'view.unsplit';

  // Code (Dart analysis server).
  static const completion = 'code.completion';
  static const quickFix = 'code.quickFix';
  static const goToDefinition = 'code.definition';
  static const findUsages = 'code.usages';
  static const rename = 'code.rename';
  static const format = 'code.format';
  static const optimizeImports = 'code.optimizeImports';
  static const quickDoc = 'code.quickDoc';
  static const parameterInfo = 'code.parameterInfo';
  static const restartAnalysis = 'code.restartAnalysis';

  // Run.
  static const run = 'run.run';
  static const debug = 'run.debug';
  static const stop = 'run.stop';
  static const hotReload = 'run.hotReload';
  static const hotRestart = 'run.hotRestart';
  static const editRunConfigurations = 'run.editConfigurations';
  static const runTests = 'run.tests';
  static const pubGet = 'tools.pubGet';
  static const pubUpgrade = 'tools.pubUpgrade';
  static const pubOutdated = 'tools.pubOutdated';

  // Git.
  static const commit = 'git.commit';
  static const push = 'git.push';
  static const updateProject = 'git.update';
  static const branches = 'git.branches';
  static const gitLog = 'git.log';
  static const annotate = 'git.annotate';
  static const stash = 'git.stash';
  static const cloneRepository = 'git.clone';
  static const initRepository = 'git.init';
  static const showFileHistory = 'git.fileHistory';
  static const resolveConflicts = 'git.conflicts';

  // Tool windows.
  static const hideAllToolWindows = 'window.hideAll';

  /// The toggle action for tool window [id].
  static String toolWindow(String id) => 'window.$id';
}

/// One action: what a button, menu item, shortcut and Search Everywhere entry
/// all run, with one "why disabled" reason (spec 044 Â§3.9).
class IdeAction {
  IdeAction({
    required this.id,
    required this.title,
    required this.run,
    this.category = 'General',
    this.icon,
    this.description,
    this.disabledReason,
    this.checked,
    this.keywords = const [],
    this.searchable = true,
  });

  final String id;
  final String title;
  final String category;
  final IconData? icon;
  final String? description;

  /// Runs the action. Never called while [disabledReason] returns a reason.
  final FutureOr<void> Function() run;

  /// Why the action can't run now; `null` when it can.
  final String? Function()? disabledReason;

  /// For toggles: whether the option is on.
  final bool Function()? checked;

  /// Extra words Search Everywhere matches.
  final List<String> keywords;

  /// Shown in Search Everywhere and Find Action.
  final bool searchable;

  String? get whyDisabled => disabledReason?.call();
  bool get enabled => whyDisabled == null;
}

/// Every registered action, by id.
class ActionRegistry extends ChangeNotifier {
  final Map<String, IdeAction> _actions = {};

  Iterable<IdeAction> get all => _actions.values;

  IdeAction? operator [](String id) => _actions[id];

  /// Adds [action], replacing one with the same id.
  void register(IdeAction action) {
    _actions[action.id] = action;
    notifyListeners();
  }

  void registerAll(Iterable<IdeAction> actions) {
    for (final action in actions) {
      _actions[action.id] = action;
    }
    notifyListeners();
  }

  void unregister(String id) {
    if (_actions.remove(id) != null) notifyListeners();
  }

  /// Runs [id] when it exists and is enabled. Returns whether it ran.
  Future<bool> perform(String id) async {
    final action = _actions[id];
    if (action == null || !action.enabled) return false;
    await action.run();
    return true;
  }
}

/// A keyboard shortcut: one key chord, or "Shift Shift" (a double tap).
@immutable
class ShortcutSpec {
  const ShortcutSpec(
    this.key, {
    this.control = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
  }) : doubleShift = false;

  const ShortcutSpec._doubleShift()
    : key = null,
      control = false,
      shift = false,
      alt = false,
      meta = false,
      doubleShift = true;

  static const shiftShift = ShortcutSpec._doubleShift();

  final LogicalKeyboardKey? key;
  final bool control;
  final bool shift;
  final bool alt;
  final bool meta;
  final bool doubleShift;

  static final Map<String, LogicalKeyboardKey> _named = {
    for (var i = 0; i < 26; i++)
      String.fromCharCode(65 + i): LogicalKeyboardKey(
        LogicalKeyboardKey.keyA.keyId + i,
      ),
    '0': LogicalKeyboardKey.digit0,
    '1': LogicalKeyboardKey.digit1,
    '2': LogicalKeyboardKey.digit2,
    '3': LogicalKeyboardKey.digit3,
    '4': LogicalKeyboardKey.digit4,
    '5': LogicalKeyboardKey.digit5,
    '6': LogicalKeyboardKey.digit6,
    '7': LogicalKeyboardKey.digit7,
    '8': LogicalKeyboardKey.digit8,
    '9': LogicalKeyboardKey.digit9,
    'F1': LogicalKeyboardKey.f1,
    'F2': LogicalKeyboardKey.f2,
    'F3': LogicalKeyboardKey.f3,
    'F4': LogicalKeyboardKey.f4,
    'F5': LogicalKeyboardKey.f5,
    'F6': LogicalKeyboardKey.f6,
    'F7': LogicalKeyboardKey.f7,
    'F8': LogicalKeyboardKey.f8,
    'F9': LogicalKeyboardKey.f9,
    'F10': LogicalKeyboardKey.f10,
    'F11': LogicalKeyboardKey.f11,
    'F12': LogicalKeyboardKey.f12,
    'Enter': LogicalKeyboardKey.enter,
    'Space': LogicalKeyboardKey.space,
    'Tab': LogicalKeyboardKey.tab,
    'Esc': LogicalKeyboardKey.escape,
    'Insert': LogicalKeyboardKey.insert,
    'Delete': LogicalKeyboardKey.delete,
    'Backspace': LogicalKeyboardKey.backspace,
    'Home': LogicalKeyboardKey.home,
    'End': LogicalKeyboardKey.end,
    'PageUp': LogicalKeyboardKey.pageUp,
    'PageDown': LogicalKeyboardKey.pageDown,
    'Left': LogicalKeyboardKey.arrowLeft,
    'Right': LogicalKeyboardKey.arrowRight,
    'Up': LogicalKeyboardKey.arrowUp,
    'Down': LogicalKeyboardKey.arrowDown,
    '/': LogicalKeyboardKey.slash,
    '\\': LogicalKeyboardKey.backslash,
    '`': LogicalKeyboardKey.backquote,
    ',': LogicalKeyboardKey.comma,
    '.': LogicalKeyboardKey.period,
    '-': LogicalKeyboardKey.minus,
    '=': LogicalKeyboardKey.equal,
    ';': LogicalKeyboardKey.semicolon,
    '[': LogicalKeyboardKey.bracketLeft,
    ']': LogicalKeyboardKey.bracketRight,
  };
  /// `null` for text it does not understand.
  static ShortcutSpec? parse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase() == 'shift shift') return shiftShift;
    final parts = trimmed.split('+');
    // "Ctrl++" is not used; a trailing empty part means a bad string.
    if (parts.any((part) => part.isEmpty)) return null;
    var control = false, shift = false, alt = false, meta = false;
    for (final modifier in parts.take(parts.length - 1)) {
      switch (modifier.toLowerCase()) {
        case 'ctrl' || 'control':
          control = true;
        case 'shift':
          shift = true;
        case 'alt':
          alt = true;
        case 'meta' || 'win' || 'cmd':
          meta = true;
        default:
          return null;
      }
    }
    final last = parts.last;
    final key = _named[last.length == 1 ? last.toUpperCase() : last];
    if (key == null) return null;
    return ShortcutSpec(
      key,
      control: control,
      shift: shift,
      alt: alt,
      meta: meta,
    );
  }

  /// The text form, as [parse] reads it.
  String get label {
    if (doubleShift) return 'Shift Shift';
    final name = _named.entries
        .firstWhere(
          (e) => e.value == key,
          orElse: () => MapEntry(key?.keyLabel ?? '?', key!),
        )
        .key;
    return [
      if (control) 'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      if (meta) 'Win',
      name,
    ].join('+');
  }

  /// Whether a key-down of [pressed] with these modifiers matches.
  bool matches(
    LogicalKeyboardKey pressed, {
    required bool control,
    required bool shift,
    required bool alt,
    required bool meta,
  }) =>
      !doubleShift &&
      key == pressed &&
      this.control == control &&
      this.shift == shift &&
      this.alt == alt &&
      this.meta == meta;

  @override
  bool operator ==(Object other) =>
      other is ShortcutSpec &&
      other.key == key &&
      other.control == control &&
      other.shift == shift &&
      other.alt == alt &&
      other.meta == meta &&
      other.doubleShift == doubleShift;

  @override
  int get hashCode => Object.hash(key, control, shift, alt, meta, doubleShift);

  @override
  String toString() => label;
}

/// The shortcuts in effect: a preset plus the user's changes.
class Keymap {
  Keymap(this.preset, [Map<String, String> custom = const {}]) {
    final defaults = preset == KeymapPreset.vsCode
        ? vsCodeDefaults
        : androidStudioDefaults;
    final merged = <String, List<String>>{...defaults};
    for (final entry in custom.entries) {
      merged[entry.key] = entry.value.trim().isEmpty
          ? const []
          : entry.value.split(',').map((s) => s.trim()).toList();
    }
    for (final entry in merged.entries) {
      final specs = [for (final text in entry.value) ?ShortcutSpec.parse(text)];
      if (specs.isEmpty) continue;
      _byAction[entry.key] = specs;
      for (final spec in specs) {
        (_byShortcut[spec] ??= []).add(entry.key);
      }
    }
  }

  final KeymapPreset preset;
  final Map<String, List<ShortcutSpec>> _byAction = {};
  final Map<ShortcutSpec, List<String>> _byShortcut = {};

  /// The shortcuts of [actionId] (first is the main one).
  List<ShortcutSpec> shortcutsOf(String actionId) =>
      _byAction[actionId] ?? const [];

  /// The main shortcut's label, or `null`.
  String? labelOf(String actionId) => shortcutsOf(actionId).firstOrNull?.label;

  /// The actions bound to [spec].
  List<String> actionsFor(ShortcutSpec spec) => _byShortcut[spec] ?? const [];

  /// The action for a key-down, when exactly one is bound (several bound
  /// actions are a conflict and the first registered one wins).
  String? actionForKey(
    LogicalKeyboardKey key, {
    required bool control,
    required bool shift,
    required bool alt,
    required bool meta,
  }) {
    for (final entry in _byShortcut.entries) {
      if (entry.key.matches(
        key,
        control: control,
        shift: shift,
        alt: alt,
        meta: meta,
      )) {
        return entry.value.first;
      }
    }
    return null;
  }

  /// The action bound to "Shift Shift", if any.
  String? get doubleShiftAction =>
      _byShortcut[ShortcutSpec.shiftShift]?.firstOrNull;

  /// Shortcuts bound to more than one action.
  Map<ShortcutSpec, List<String>> get conflicts => {
    for (final entry in _byShortcut.entries)
      if (entry.value.length > 1) entry.key: entry.value,
  };

  static String _tool(String id) => IdeActionIds.toolWindow(id);

  /// Android Studio's Windows keymap, for the actions the IDE has.
  static final Map<String, List<String>> androidStudioDefaults = {
    IdeActionIds.searchEverywhere: ['Shift Shift'],
    IdeActionIds.findAction: ['Ctrl+Shift+A'],
    IdeActionIds.goToFile: ['Ctrl+Shift+N'],
    IdeActionIds.goToSymbol: ['Ctrl+Alt+Shift+N'],
    IdeActionIds.recentFiles: ['Ctrl+E'],
    IdeActionIds.recentLocations: ['Ctrl+Shift+E'],
    IdeActionIds.navigateBack: ['Ctrl+Alt+Left'],
    IdeActionIds.navigateForward: ['Ctrl+Alt+Right'],
    IdeActionIds.goToLine: ['Ctrl+G'],
    IdeActionIds.fileStructure: ['Ctrl+F12'],
    IdeActionIds.settings: ['Ctrl+Alt+S'],
    IdeActionIds.save: ['Ctrl+S'],
    IdeActionIds.saveAll: ['Ctrl+Shift+S'],
    IdeActionIds.closeTab: ['Ctrl+F4'],
    IdeActionIds.reopenClosedTab: ['Ctrl+Shift+T'],
    IdeActionIds.find: ['Ctrl+F'],
    IdeActionIds.replace: ['Ctrl+R'],
    IdeActionIds.findInFiles: ['Ctrl+Shift+F'],
    IdeActionIds.replaceInFiles: ['Ctrl+Shift+R'],
    IdeActionIds.commentLine: ['Ctrl+/'],
    IdeActionIds.duplicateLine: ['Ctrl+D'],
    IdeActionIds.deleteLine: ['Ctrl+Y'],
    IdeActionIds.moveLineUp: ['Alt+Shift+Up'],
    IdeActionIds.moveLineDown: ['Alt+Shift+Down'],
    IdeActionIds.completion: ['Ctrl+Space'],
    IdeActionIds.quickFix: ['Alt+Enter'],
    IdeActionIds.goToDefinition: ['Ctrl+B'],
    IdeActionIds.findUsages: ['Alt+F7'],
    IdeActionIds.rename: ['Shift+F6'],
    IdeActionIds.format: ['Ctrl+Alt+L'],
    IdeActionIds.optimizeImports: ['Ctrl+Alt+O'],
    IdeActionIds.quickDoc: ['Ctrl+Q'],
    IdeActionIds.parameterInfo: ['Ctrl+P'],
    IdeActionIds.run: ['Shift+F10'],
    IdeActionIds.debug: ['Shift+F9'],
    IdeActionIds.stop: ['Ctrl+F2'],
    IdeActionIds.hotReload: ['Ctrl+\\'],
    IdeActionIds.hotRestart: ['Ctrl+Shift+\\'],
    IdeActionIds.commit: ['Ctrl+K'],
    IdeActionIds.push: ['Ctrl+Shift+K'],
    IdeActionIds.updateProject: ['Ctrl+T'],
    IdeActionIds.hideAllToolWindows: ['Ctrl+Shift+F12'],
    _tool('project'): ['Alt+1'],
    _tool('commit'): ['Alt+0'],
    _tool('find'): ['Alt+3'],
    _tool('run'): ['Alt+4'],
    _tool('deviceLogs'): ['Alt+5'],
    _tool('problems'): ['Alt+6'],
    _tool('structure'): ['Alt+7'],
    _tool('git'): ['Alt+9'],
    _tool('terminal'): ['Alt+F12'],
  };

  /// VS Code's Windows keymap, for the actions the IDE has.
  static final Map<String, List<String>> vsCodeDefaults = {
    IdeActionIds.searchEverywhere: ['Ctrl+P'],
    IdeActionIds.findAction: ['Ctrl+Shift+P', 'F1'],
    IdeActionIds.goToFile: ['Ctrl+E'],
    IdeActionIds.goToSymbol: ['Ctrl+T'],
    IdeActionIds.navigateBack: ['Alt+Left'],
    IdeActionIds.navigateForward: ['Alt+Right'],
    IdeActionIds.goToLine: ['Ctrl+G'],
    IdeActionIds.fileStructure: ['Ctrl+Shift+O'],
    IdeActionIds.settings: ['Ctrl+,'],
    IdeActionIds.save: ['Ctrl+S'],
    IdeActionIds.closeTab: ['Ctrl+W', 'Ctrl+F4'],
    IdeActionIds.reopenClosedTab: ['Ctrl+Shift+T'],
    IdeActionIds.find: ['Ctrl+F'],
    IdeActionIds.replace: ['Ctrl+H'],
    IdeActionIds.findInFiles: ['Ctrl+Shift+F'],
    IdeActionIds.replaceInFiles: ['Ctrl+Shift+H'],
    IdeActionIds.commentLine: ['Ctrl+/'],
    IdeActionIds.duplicateLine: ['Alt+Shift+Down'],
    IdeActionIds.deleteLine: ['Ctrl+Shift+K'],
    IdeActionIds.moveLineUp: ['Alt+Up'],
    IdeActionIds.moveLineDown: ['Alt+Down'],
    IdeActionIds.completion: ['Ctrl+Space'],
    IdeActionIds.quickFix: ['Ctrl+.'],
    IdeActionIds.goToDefinition: ['F12'],
    IdeActionIds.findUsages: ['Shift+F12'],
    IdeActionIds.rename: ['F2'],
    IdeActionIds.format: ['Alt+Shift+F'],
    IdeActionIds.optimizeImports: ['Alt+Shift+O'],
    IdeActionIds.parameterInfo: ['Ctrl+Shift+Space'],
    IdeActionIds.run: ['Ctrl+F5'],
    IdeActionIds.debug: ['F5'],
    IdeActionIds.stop: ['Shift+F5'],
    IdeActionIds.hotReload: ['Ctrl+\\'],
    IdeActionIds.hotRestart: ['Ctrl+Shift+F5'],
    IdeActionIds.hideAllToolWindows: ['Ctrl+J'],
    _tool('project'): ['Ctrl+Shift+E'],
    _tool('git'): ['Ctrl+Shift+G'],
    _tool('problems'): ['Ctrl+Shift+M'],
    _tool('run'): ['Ctrl+Shift+Y'],
    _tool('terminal'): ['Ctrl+`'],
  };
}
