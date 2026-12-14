import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'project_files.dart';

/// Every file in the project (relative paths with `/`), for Go to file and
/// Search Everywhere. Excluded folders (build output, tools) are skipped.
class FileIndex extends ChangeNotifier {
  FileIndex(this.root);

  final String root;

  List<String> _files = const [];
  bool _scanning = false;
  bool _truncated = false;
  Timer? _refreshTimer;

  List<String> get files => _files;
  bool get scanning => _scanning;

  /// More than [maxFiles] files were found; the rest are not indexed.
  bool get truncated => _truncated;

  static const maxFiles = 60000;

  /// Scans the project in a background isolate.
  Future<void> scan() async {
    if (_scanning) return;
    _scanning = true;
    notifyListeners();
    final rootPath = root;
    try {
      final result = await Isolate.run(() => scanSync(rootPath));
      _files = result.files;
      _truncated = result.truncated;
    } on Object {
      // A folder that vanished mid-scan keeps the previous index.
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  /// Rescans soon (after a burst of file events).
  void scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 600), scan);
  }

  /// The synchronous walk (runs in an isolate; public for tests).
  static ({List<String> files, bool truncated}) scanSync(String root) {
    final files = <String>[];
    var truncated = false;
    final pending = <Directory>[Directory(root)];
    while (pending.isNotEmpty) {
      final dir = pending.removeLast();
      List<FileSystemEntity> children;
      try {
        children = dir.listSync(followLinks: false);
      } on FileSystemException {
        continue;
      }
      for (final entity in children) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (!ProjectFileService.isExcludedName(name)) pending.add(entity);
        } else if (entity is File) {
          if (files.length >= maxFiles) {
            truncated = true;
            break;
          }
          files.add(p.relative(entity.path, from: root).replaceAll('\\', '/'));
        }
      }
      if (truncated) break;
    }
    files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return (files: files, truncated: truncated);
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }
}
