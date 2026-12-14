import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../src/workspace/documents.dart';

/// One tab in the editor area.
sealed class EditorTab {
  /// Stable identity (a file path key, or a view id).
  String get key;
  String get title;
  String? get tooltip;
  IconData get icon;
  bool get dirty;
}

/// A file tab: a text document, an image, or an error ("too large").
class FileTab extends EditorTab {
  FileTab(this.path);

  final String path;
  Document? document;
  Object? error;
  bool loading = true;

  /// Where to put the caret once the editor is laid out.
  ({int line, int column, int length})? pendingReveal;

  bool get isImage => isImagePath(path);

  @override
  String get key => keyOf(path);

  static String keyOf(String path) {
    final normalized = p.normalize(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  @override
  String get title => p.basename(path);

  @override
  String? get tooltip => path;

  @override
  IconData get icon => iconForFile(path);

  @override
  bool get dirty => document?.dirty ?? false;
}

/// A non-file tab: a hosted Studio page, a diff, the merge tool…
class ViewTab extends EditorTab {
  ViewTab({
    required this.key,
    required this.title,
    required this.icon,
    required this.builder,
    this.tooltip,
    this._isDirty,
  });

  @override
  final String key;
  @override
  final String title;
  @override
  final IconData icon;
  @override
  final String? tooltip;
  final WidgetBuilder builder;
  final bool Function()? _isDirty;

  @override
  bool get dirty => _isDirty?.call() ?? false;
}

/// An icon for a file, by kind.
IconData iconForFile(String path) {
  if (isImagePath(path)) return Icons.image_outlined;
  return switch (languageOf(path)) {
    'dart' => Icons.flutter_dash,
    'yaml' => Icons.settings_suggest_outlined,
    'json' => Icons.data_object,
    'xml' => Icons.code,
    'markdown' => Icons.article_outlined,
    'swift' || 'objectivec' || 'kotlin' || 'java' => Icons.code,
    'ruby' || 'bash' || 'powershell' || 'dos' || 'makefile' => Icons.terminal,
    _ => Icons.insert_drive_file_outlined,
  };
}

/// A group of tabs (one side of a split).
class EditorGroup extends ChangeNotifier {
  final List<EditorTab> tabs = [];
  final Set<String> pinned = {};
  int activeIndex = -1;

  EditorTab? get active =>
      activeIndex >= 0 && activeIndex < tabs.length ? tabs[activeIndex] : null;

  int indexOfKey(String key) => tabs.indexWhere((t) => t.key == key);

  void activate(int index) {
    if (index == activeIndex || index < 0 || index >= tabs.length) return;
    activeIndex = index;
    notifyListeners();
  }

  void _add(EditorTab tab) {
    final insertAt = activeIndex < 0 ? tabs.length : activeIndex + 1;
    tabs.insert(insertAt.clamp(0, tabs.length), tab);
    activeIndex = tabs.indexOf(tab);
    notifyListeners();
  }

  void _remove(EditorTab tab) {
    final index = tabs.indexOf(tab);
    if (index < 0) return;
    tabs.removeAt(index);
    pinned.remove(tab.key);
    if (activeIndex >= tabs.length) activeIndex = tabs.length - 1;
    if (index < activeIndex) activeIndex--;
    notifyListeners();
  }

  void togglePin(EditorTab tab) {
    if (!pinned.remove(tab.key)) pinned.add(tab.key);
    // Pinned tabs move to the front.
    tabs.sort((a, b) {
      final pa = pinned.contains(a.key) ? 0 : 1;
      final pb = pinned.contains(b.key) ? 0 : 1;
      return pa.compareTo(pb);
    });
    final current = active;
    activeIndex = current == null ? -1 : tabs.indexOf(current);
    notifyListeners();
  }

  /// Rebuild listeners (a tab's dirty state changed).
  void refresh() => notifyListeners();
}

/// A caret position for Back / Forward and Recent locations.
class NavLocation {
  const NavLocation(this.path, this.line, this.column);
  final String path;
  final int line;
  final int column;
}

/// The editor area: one or two tab groups, navigation history and recent
/// files (spec 044 §3.1, §3.3).
class EditorArea extends ChangeNotifier {
  EditorArea(this.documents);

  final DocumentStore documents;
  final List<EditorGroup> groups = [EditorGroup()];
  int activeGroupIndex = 0;
  Axis splitAxis = Axis.horizontal;

  /// Most recent first.
  final List<String> recentFiles = [];
  final List<NavLocation> recentLocations = [];
  final List<NavLocation> _back = [];
  final List<NavLocation> _forward = [];
  final List<String> _closed = [];

  /// Bumped to ask the active editor to take the keyboard focus.
  final ValueNotifier<int> focusRequest = ValueNotifier(0);

  /// The tab whose editor should take the focus once it is built (a file
  /// opened from the tree: its editor did not exist when it was asked).
  String? focusKey;

  EditorGroup get activeGroup =>
      groups[activeGroupIndex.clamp(0, groups.length - 1)];
  EditorTab? get activeTab => activeGroup.active;
  FileTab? get activeFileTab =>
      activeTab is FileTab ? activeTab! as FileTab : null;
  Document? get activeDocument => activeFileTab?.document;
  bool get isSplit => groups.length > 1;
  bool get canGoBack => _back.isNotEmpty;
  bool get canGoForward => _forward.isNotEmpty;
  bool get canReopen => _closed.isNotEmpty;

  /// Every open file tab (all groups).
  Iterable<FileTab> get fileTabs =>
      groups.expand((g) => g.tabs).whereType<FileTab>();

  void activateGroup(int index) {
    if (index == activeGroupIndex || index < 0 || index >= groups.length) {
      return;
    }
    activeGroupIndex = index;
    notifyListeners();
  }

  NavLocation? _currentLocation() {
    final tab = activeFileTab;
    final doc = tab?.document;
    if (tab == null || doc == null) return null;
    final caret = doc.caret;
    return NavLocation(tab.path, caret.line, caret.column);
  }

  /// Opens [path] (or shows its tab) and moves the caret to [line]:[column]
  /// (0-based) when given.
  Future<FileTab> openFile(
    String path, {
    int? line,
    int column = 0,
    int length = 0,
    bool focus = true,
    bool record = true,
  }) async {
    final from = _currentLocation();
    final group = activeGroup;
    final key = FileTab.keyOf(path);
    var index = group.indexOfKey(key);
    FileTab tab;
    if (index >= 0) {
      tab = group.tabs[index] as FileTab;
      group.activate(index);
    } else {
      tab = FileTab(path);
      group._add(tab);
      unawaited(_load(tab, group));
    }
    if (line != null) {
      tab.pendingReveal = (line: line, column: column, length: length);
      if (tab.document != null) group.refresh();
    }
    // Jumps inside one file count too (Go to declaration a few lines up),
    // as in Android Studio; moving a line or two does not.
    final jumped =
        from != null &&
        (from.path != path ||
            (line != null && (from.line - line).abs() > 2));
    if (record && jumped) {
      _back.add(from);
      _forward.clear();
      if (_back.length > 100) _back.removeAt(0);
    }
    _rememberRecent(path, line ?? 0, column);
    if (focus) {
      focusKey = tab.key;
      focusRequest.value++;
    }
    notifyListeners();
    return tab;
  }

  Future<void> _load(FileTab tab, EditorGroup group) async {
    if (tab.isImage) {
      tab.loading = false;
      group.refresh();
      return;
    }
    try {
      final document = await documents.open(tab.path);
      tab.document = document;
      document.addListener(group.refresh);
    } on Object catch (e) {
      tab.error = e;
    }
    tab.loading = false;
    group.refresh();
    notifyListeners();
  }

  void _rememberRecent(String path, int line, int column) {
    final key = FileTab.keyOf(path);
    recentFiles
      ..removeWhere((r) => FileTab.keyOf(r) == key)
      ..insert(0, path);
    if (recentFiles.length > 50) recentFiles.removeLast();
    recentLocations
      ..removeWhere((l) => FileTab.keyOf(l.path) == key)
      ..insert(0, NavLocation(path, line, column));
    if (recentLocations.length > 30) recentLocations.removeLast();
  }

  /// Shows a non-file tab (or switches to it when already open).
  void openView(ViewTab tab) {
    final group = activeGroup;
    final index = group.indexOfKey(tab.key);
    if (index >= 0) {
      group.activate(index);
    } else {
      group._add(tab);
    }
    notifyListeners();
  }

  /// Closes [tab]. A dirty file asks [confirm] first: true saves, false
  /// discards, null cancels. Returns whether the tab closed.
  Future<bool> close(
    EditorTab tab, {
    Future<bool?> Function(Document document)? confirm,
  }) async {
    final group = groups.firstWhere(
      (g) => g.tabs.contains(tab),
      orElse: () => activeGroup,
    );
    if (tab is FileTab) {
      final doc = tab.document;
      final elsewhere = groups.any(
        (g) => g != group && g.indexOfKey(tab.key) >= 0,
      );
      if (doc != null && doc.dirty && !elsewhere) {
        final answer = await confirm?.call(doc);
        if (answer == null) return false;
        if (answer) {
          await documents.save(doc);
        } else {
          await documents.reload(doc);
        }
      }
      doc?.removeListener(group.refresh);
      if (doc != null && !elsewhere) documents.close(doc);
      _closed.add(tab.path);
      if (_closed.length > 30) _closed.removeAt(0);
    }
    group._remove(tab);
    if (group.tabs.isEmpty && groups.length > 1) {
      groups.remove(group);
      activeGroupIndex = 0;
    }
    notifyListeners();
    return true;
  }

  Future<void> closeOthers(
    EditorTab keep, {
    Future<bool?> Function(Document)? confirm,
  }) async {
    final group = groups.firstWhere(
      (g) => g.tabs.contains(keep),
      orElse: () => activeGroup,
    );
    for (final tab in List.of(group.tabs)) {
      if (tab != keep && !group.pinned.contains(tab.key)) {
        if (!await close(tab, confirm: confirm)) return;
      }
    }
  }

  Future<bool> closeAll({Future<bool?> Function(Document)? confirm}) async {
    for (final group in List.of(groups)) {
      for (final tab in List.of(group.tabs)) {
        if (!await close(tab, confirm: confirm)) return false;
      }
    }
    return true;
  }

  Future<void> reopenClosed() async {
    if (_closed.isEmpty) return;
    final path = _closed.removeLast();
    if (File(path).existsSync()) await openFile(path);
  }

  /// Splits the editor: the active tab also opens in a new group.
  Future<void> split(Axis axis) async {
    final tab = activeTab;
    splitAxis = axis;
    if (groups.length == 1) groups.add(EditorGroup());
    activeGroupIndex = groups.length - 1;
    notifyListeners();
    if (tab is FileTab) {
      await openFile(tab.path, record: false);
    } else if (tab is ViewTab) {
      openView(tab);
    }
  }

  void unsplit() {
    if (groups.length < 2) return;
    final keep = groups.first;
    for (final group in groups.skip(1)) {
      for (final tab in group.tabs) {
        if (keep.indexOfKey(tab.key) < 0) keep.tabs.add(tab);
        if (tab is FileTab) tab.document?.removeListener(group.refresh);
      }
    }
    for (final tab in keep.tabs.whereType<FileTab>()) {
      tab.document?.removeListener(keep.refresh);
      tab.document?.addListener(keep.refresh);
    }
    groups.removeRange(1, groups.length);
    activeGroupIndex = 0;
    if (keep.activeIndex < 0 && keep.tabs.isNotEmpty) keep.activeIndex = 0;
    notifyListeners();
  }

  Future<void> goBack() async {
    if (_back.isEmpty) return;
    final current = _currentLocation();
    final target = _back.removeLast();
    if (current != null) _forward.add(current);
    await openFile(
      target.path,
      line: target.line,
      column: target.column,
      record: false,
    );
  }

  Future<void> goForward() async {
    if (_forward.isEmpty) return;
    final current = _currentLocation();
    final target = _forward.removeLast();
    if (current != null) _back.add(current);
    await openFile(
      target.path,
      line: target.line,
      column: target.column,
      record: false,
    );
  }

  /// A file was renamed or moved on disk: retarget its tabs.
  void fileMoved(String from, String to) {
    final key = FileTab.keyOf(from);
    for (final group in groups) {
      final index = group.indexOfKey(key);
      if (index < 0) continue;
      final old = group.tabs[index] as FileTab;
      old.document?.removeListener(group.refresh);
      if (old.document != null) documents.close(old.document!);
      final tab = FileTab(to);
      group.tabs[index] = tab;
      unawaited(_load(tab, group));
    }
    notifyListeners();
  }

  /// A file was deleted: close its clean tabs.
  Future<void> fileDeleted(String path) async {
    final key = FileTab.keyOf(path);
    for (final group in List.of(groups)) {
      final index = group.indexOfKey(key);
      if (index < 0) continue;
      final tab = group.tabs[index] as FileTab;
      if (!tab.dirty) await close(tab);
    }
  }

  /// Open files for the next session.
  Map<String, Object?> toJson() => {
    'files': [for (final t in groups.first.tabs.whereType<FileTab>()) t.path],
    'active': activeFileTab?.path,
    'recent': recentFiles.take(30).toList(),
  };

  Future<void> restore(Object? json) async {
    if (json is! Map) return;
    final files = json['files'];
    if (json['recent'] is List) {
      recentFiles.addAll([
        for (final r in json['recent'] as List)
          if (r is String && File(r).existsSync()) r,
      ]);
    }
    if (files is List) {
      for (final path in files) {
        if (path is String && File(path).existsSync()) {
          await openFile(path, focus: false, record: false);
        }
      }
    }
    final active = json['active'];
    if (active is String && File(active).existsSync()) {
      await openFile(active, focus: false, record: false);
    }
  }

  @override
  void dispose() {
    for (final group in groups) {
      for (final tab in group.tabs.whereType<FileTab>()) {
        tab.document?.removeListener(group.refresh);
      }
      group.dispose();
    }
    focusRequest.dispose();
    super.dispose();
  }
}
