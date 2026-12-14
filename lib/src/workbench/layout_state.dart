import 'package:flutter/foundation.dart';

/// Where a tool window docks (spec 044 §1).
enum ToolWindowSide { left, right, bottom }

/// The workbench's tool-window layout: which window is open on each side,
/// panel sizes, and windows the user moved to another side.
///
/// Pure UI state; persisted per project in `IdeSettings.workbenchLayouts`.
class WorkbenchLayout extends ChangeNotifier {
  WorkbenchLayout({
    Map<ToolWindowSide, String?>? active,
    Map<ToolWindowSide, double>? sizes,
    Map<String, ToolWindowSide>? moved,
  }) : _active = {
         ToolWindowSide.left: 'project',
         ToolWindowSide.right: null,
         ToolWindowSide.bottom: 'run',
         ...?active,
       },
       _sizes = {
         ToolWindowSide.left: 280,
         ToolWindowSide.right: 320,
         ToolWindowSide.bottom: 240,
         ...?sizes,
       },
       _moved = {...?moved};

  final Map<ToolWindowSide, String?> _active;
  final Map<ToolWindowSide, double> _sizes;
  final Map<String, ToolWindowSide> _moved;

  static const minSize = {
    ToolWindowSide.left: 180.0,
    ToolWindowSide.right: 220.0,
    ToolWindowSide.bottom: 110.0,
  };
  static const maxSize = {
    ToolWindowSide.left: 700.0,
    ToolWindowSide.right: 760.0,
    ToolWindowSide.bottom: 900.0,
  };

  /// The open tool window on [side], or `null`.
  String? activeOn(ToolWindowSide side) => _active[side];

  double sizeOf(ToolWindowSide side) => _sizes[side]!;

  /// The side [id] docks on: the user's choice, else [defaultSide].
  ToolWindowSide sideOf(String id, ToolWindowSide defaultSide) =>
      _moved[id] ?? defaultSide;

  bool isOpen(String id) => _active.values.contains(id);

  /// Opens [id] on [side], replacing the window open there.
  void open(String id, ToolWindowSide side) {
    if (_active[side] == id) return;
    _active[side] = id;
    notifyListeners();
  }

  /// Opens [id], or hides it when it is already open (a stripe click).
  void toggle(String id, ToolWindowSide side) {
    _active[side] = _active[side] == id ? null : id;
    notifyListeners();
  }

  void hide(ToolWindowSide side) {
    if (_active[side] == null) return;
    _active[side] = null;
    notifyListeners();
  }

  /// Hides every tool window; returns what was open so it can come back.
  Map<ToolWindowSide, String?> hideAll() {
    final before = Map.of(_active);
    for (final side in ToolWindowSide.values) {
      _active[side] = null;
    }
    notifyListeners();
    return before;
  }

  void restore(Map<ToolWindowSide, String?> state) {
    _active.addAll(state);
    notifyListeners();
  }

  void resize(ToolWindowSide side, double size) {
    final next = size.clamp(minSize[side]!, maxSize[side]!).toDouble();
    if (next == _sizes[side]) return;
    _sizes[side] = next;
    notifyListeners();
  }

  /// Moves [id] to [side] (and opens it there).
  void move(String id, ToolWindowSide from, ToolWindowSide side) {
    if (_active[from] == id) _active[from] = null;
    _moved[id] = side;
    _active[side] = id;
    notifyListeners();
  }

  Map<String, Object?> toJson() => {
    'active': {for (final e in _active.entries) e.key.name: e.value},
    'sizes': {for (final e in _sizes.entries) e.key.name: e.value},
    'moved': {for (final e in _moved.entries) e.key: e.value.name},
  };

  /// Restores a saved layout; anything malformed falls back to defaults.
  factory WorkbenchLayout.fromJson(Object? json) {
    if (json is! Map) return WorkbenchLayout();
    ToolWindowSide? side(Object? name) =>
        ToolWindowSide.values.where((s) => s.name == name).firstOrNull;
    final active = <ToolWindowSide, String?>{};
    final rawActive = json['active'];
    if (rawActive is Map) {
      for (final entry in rawActive.entries) {
        final s = side(entry.key);
        if (s != null && (entry.value == null || entry.value is String)) {
          active[s] = entry.value as String?;
        }
      }
    }
    final sizes = <ToolWindowSide, double>{};
    final rawSizes = json['sizes'];
    if (rawSizes is Map) {
      for (final entry in rawSizes.entries) {
        final s = side(entry.key);
        final v = entry.value;
        if (s != null && v is num && v.isFinite) {
          sizes[s] = v.toDouble().clamp(minSize[s]!, maxSize[s]!).toDouble();
        }
      }
    }
    final moved = <String, ToolWindowSide>{};
    final rawMoved = json['moved'];
    if (rawMoved is Map) {
      for (final entry in rawMoved.entries) {
        final s = side(entry.value);
        if (entry.key is String && s != null) moved[entry.key as String] = s;
      }
    }
    return WorkbenchLayout(active: active, sizes: sizes, moved: moved);
  }
}
