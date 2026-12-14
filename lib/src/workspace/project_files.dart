import 'dart:io';

import 'package:path/path.dart' as p;

import '../workbench/tool_launcher.dart';
import 'text_codec.dart';

/// A path that would leave the project folder (spec 044 §4.4).
class OutsideProjectException implements Exception {
  OutsideProjectException(this.path);
  final String path;

  @override
  String toString() => 'This path is outside the project: $path';
}

/// One row of a folder listing.
class FileEntry {
  const FileEntry({
    required this.path,
    required this.isDirectory,
    this.excluded = false,
    this.isLink = false,
  });

  final String path;
  final bool isDirectory;

  /// Build output and tool folders: shown dimmed, skipped by search.
  final bool excluded;
  final bool isLink;

  String get name => p.basename(path);
}

/// File access confined to one project root. Every path is checked to stay
/// inside it, symlinks included; deletes go to the Recycle Bin.
class ProjectFileService {
  ProjectFileService(String root, {this._launcher}) : root = _canonical(root);

  /// The canonical project root.
  final String root;
  final ToolLauncher? _launcher;

  /// Folders hidden from the tree.
  static const hiddenNames = {'.git'};

  /// Folders shown dimmed and skipped by search and the file index.
  static const excludedNames = {
    'build',
    '.dart_tool',
    '.idea',
    '.gradle',
    'Pods',
    '.symlinks',
    'ephemeral',
    'node_modules',
    '.fvm',
    '.pub-cache',
    '.git',
  };

  /// Files larger than this open read-only (spec 044 §3.1).
  static const readOnlyBytes = 5 * 1024 * 1024;

  /// Files larger than this are offered to another editor.
  static const tooLargeBytes = 20 * 1024 * 1024;

  static String _canonical(String path) {
    var absolute = p.normalize(p.absolute(path));
    try {
      final type = FileSystemEntity.typeSync(absolute, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        absolute = p.normalize(
          type == FileSystemEntityType.directory
              ? Directory(absolute).resolveSymbolicLinksSync()
              : File(absolute).resolveSymbolicLinksSync(),
        );
      }
    } on FileSystemException {
      // Keep the plain absolute path.
    }
    return absolute;
  }

  /// [path] resolved (symlinks included) for the containment check. A path
  /// that does not exist yet resolves through its closest existing parent.
  String canonical(String path) {
    final absolute = p.normalize(
      p.isAbsolute(path) ? path : p.join(root, path),
    );
    if (FileSystemEntity.typeSync(absolute) != FileSystemEntityType.notFound) {
      return _canonical(absolute);
    }
    final parent = p.dirname(absolute);
    if (parent == absolute) return absolute;
    return p.join(canonical(parent), p.basename(absolute));
  }

  bool _equals(String a, String b) =>
      Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;

  bool contains(String path) {
    final c = canonical(path);
    if (_equals(c, root)) return true;
    return Platform.isWindows
        ? p.isWithin(root.toLowerCase(), c.toLowerCase())
        : p.isWithin(root, c);
  }

  /// The absolute form of [path]; throws when it leaves the project.
  String checked(String path) {
    final absolute = p.normalize(
      p.isAbsolute(path) ? path : p.join(root, path),
    );
    if (!contains(absolute)) throw OutsideProjectException(path);
    return absolute;
  }

  /// [path] relative to the root, with `/` separators.
  String relative(String path) =>
      p.relative(path, from: root).replaceAll('\\', '/');

  static bool isExcludedName(String name) => excludedNames.contains(name);

  /// The children of [directory]: folders first, then files, by name.
  Future<List<FileEntry>> list(String directory) async {
    final dir = Directory(checked(directory));
    final entries = <FileEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (hiddenNames.contains(name)) continue;
      final isLink = entity is Link;
      var isDirectory = entity is Directory;
      if (isLink) {
        isDirectory =
            FileSystemEntity.typeSync(entity.path) ==
            FileSystemEntityType.directory;
      }
      entries.add(
        FileEntry(
          path: entity.path,
          isDirectory: isDirectory,
          excluded: isDirectory && isExcludedName(name),
          isLink: isLink,
        ),
      );
    }
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  Future<DecodedText> read(String path) async =>
      TextCodec.decode(await File(checked(path)).readAsBytes());

  Future<void> write(
    String path,
    String text, {
    TextEncodingKind encoding = TextEncodingKind.utf8,
    LineEnding lineEnding = LineEnding.lf,
  }) async {
    final file = File(checked(path));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      TextCodec.encode(text, encoding: encoding, lineEnding: lineEnding),
      flush: true,
    );
  }

  /// Creates an empty file named [name] in [directory]; returns its path.
  Future<String> createFile(String directory, String name) async {
    final path = checked(p.join(directory, _validName(name)));
    final file = File(path);
    if (await file.exists() || await Directory(path).exists()) {
      throw FileSystemException('A file with this name already exists', path);
    }
    await file.create(recursive: true);
    return path;
  }

  Future<String> createDirectory(String directory, String name) async {
    final path = checked(p.join(directory, _validName(name)));
    if (await Directory(path).exists() || await File(path).exists()) {
      throw FileSystemException('A file with this name already exists', path);
    }
    await Directory(path).create(recursive: true);
    return path;
  }

  /// Renames [path] to [newName] in the same folder; returns the new path.
  Future<String> rename(String path, String newName) async {
    final from = checked(path);
    final to = checked(p.join(p.dirname(from), _validName(newName)));
    if (_equals(from, to) && from == to) return to;
    final type = FileSystemEntity.typeSync(from, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(from).rename(to);
    } else {
      await File(from).rename(to);
    }
    return to;
  }

  /// Sends [path] to the Recycle Bin on Windows. Elsewhere, and when the
  /// Recycle Bin is not reachable, it is deleted for good (`recycled: false`).
  Future<({bool recycled})> delete(String path) async {
    final target = checked(path);
    if (_equals(target, root)) {
      throw FileSystemException('The project folder itself is not deleted');
    }
    final isDir =
        FileSystemEntity.typeSync(target, followLinks: false) ==
        FileSystemEntityType.directory;
    final launcher = _launcher;
    if (Platform.isWindows && launcher != null) {
      final result = await launcher.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          'Add-Type -AssemblyName Microsoft.VisualBasic; '
              '[Microsoft.VisualBasic.FileIO.FileSystem]::'
              '${isDir ? 'DeleteDirectory' : 'DeleteFile'}('
              r'$env:STUDIO_DELETE_PATH, '
              "'OnlyErrorDialogs', 'SendToRecycleBin')",
        ],
        environment: {...Platform.environment, 'STUDIO_DELETE_PATH': target},
        timeout: const Duration(seconds: 30),
      );
      if (result.ok &&
          FileSystemEntity.typeSync(target) == FileSystemEntityType.notFound) {
        return (recycled: true);
      }
    }
    if (isDir) {
      await Directory(target).delete(recursive: true);
    } else {
      await File(target).delete();
    }
    return (recycled: false);
  }

  static String _validName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        trimmed == '.' ||
        trimmed == '..' ||
        RegExp(r'[<>:"|?*\x00-\x1F]').hasMatch(trimmed)) {
      throw FileSystemException('This name is not allowed', name);
    }
    return trimmed;
  }
}
