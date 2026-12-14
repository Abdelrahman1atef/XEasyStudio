import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:watcher/watcher.dart';

import 'project_files.dart';

/// A burst of file changes in the project.
class FileChanges {
  const FileChanges(this.paths, {required this.structural});

  /// Absolute paths that changed.
  final Set<String> paths;

  /// Files were added or removed (the tree and the index need a refresh).
  final bool structural;
}

/// Watches the project folder and reports changes in bursts. Changes inside
/// excluded folders (build output, `.dart_tool`) are ignored, except `.git`
/// HEAD and index changes, which the git view needs.
class ProjectWatcher {
  ProjectWatcher(
    this.root, {
    this._debounce = const Duration(milliseconds: 250),
  });

  final String root;
  final Duration _debounce;
  final _controller = StreamController<FileChanges>.broadcast();
  StreamSubscription<WatchEvent>? _subscription;
  Timer? _timer;
  final Set<String> _pending = {};
  bool _structural = false;

  /// Git state changed (commit, checkout, staging done outside the IDE).
  final _gitController = StreamController<void>.broadcast();

  Stream<FileChanges> get changes => _controller.stream;
  Stream<void> get gitChanges => _gitController.stream;

  void start() {
    if (_subscription != null) return;
    try {
      _subscription = DirectoryWatcher(root).events
          .listen(_onEvent, onError: (Object _) {});
    } on Object {
      // Watching is a convenience: without it, focus checks still run.
    }
  }

  void _onEvent(WatchEvent event) {
    final relative = p.relative(event.path, from: root);
    final parts = p.split(relative);
    if (parts.isNotEmpty && parts.first == '.git') {
      if (parts.length == 2 &&
          const {
            'HEAD',
            'index',
            'ORIG_HEAD',
            'MERGE_HEAD',
          }.contains(parts[1])) {
        _gitController.add(null);
      } else if (parts.length > 1 && parts[1] == 'refs') {
        _gitController.add(null);
      }
      return;
    }
    if (parts.any(ProjectFileService.isExcludedName)) return;
    _pending.add(event.path);
    if (event.type != ChangeType.MODIFY) _structural = true;
    _timer?.cancel();
    _timer = Timer(_debounce, _flush);
  }

  void _flush() {
    if (_pending.isEmpty) return;
    _controller.add(FileChanges({..._pending}, structural: _structural));
    _pending.clear();
    _structural = false;
  }

  Future<void> dispose() async {
    _timer?.cancel();
    await _subscription?.cancel();
    await _controller.close();
    await _gitController.close();
  }
}
