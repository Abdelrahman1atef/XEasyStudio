import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'documents.dart';
import 'text_codec.dart';

/// A stable short name for [text] (FNV-1a, 64-bit, hex): folder names for
/// paths, never a security measure.
String stableHash(String text) {
  var hash = 0xcbf29ce484222325;
  const prime = 0x100000001b3;
  for (final unit in utf8.encode(text)) {
    hash ^= unit;
    hash = hash * prime; // Wraps at 64 bits on the Dart VM.
  }
  return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

String _pathKey(String path) {
  final normalized = p.normalize(path);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

/// One saved snapshot of a file.
class HistoryRevision {
  const HistoryRevision(this.time, this.file);
  final DateTime time;
  final File file;

  Future<String> read() async =>
      TextCodec.decode(await file.readAsBytes()).text;
}

/// Local history (spec 044 §3.1): a snapshot of a file at every save, kept
/// for [keepDays] days. Works without git.
class LocalHistory {
  LocalHistory(this.directory, {this.keepDays = 14, this.maxPerFile = 200});

  final Directory directory;
  final int keepDays;
  final int maxPerFile;

  /// Snapshots larger than this are not kept.
  static const maxBytes = 2 * 1024 * 1024;

  Directory _folderOf(String path) =>
      Directory(p.join(directory.path, stableHash(_pathKey(path))));

  /// Keeps [text] as a snapshot of [path], unless it equals the last one.
  Future<void> record(String path, String text) async {
    try {
      final bytes = utf8.encode(text);
      if (bytes.length > maxBytes) return;
      final folder = _folderOf(path);
      await folder.create(recursive: true);
      final revisions = await this.revisions(path);
      if (revisions.isNotEmpty && await revisions.first.read() == text) return;
      final now = DateTime.now();
      await File(p.join(folder.path, '${now.microsecondsSinceEpoch}.txt'))
          .writeAsBytes(bytes);
      await File(p.join(folder.path, 'path.txt')).writeAsString(path);
      await _prune(folder, [...revisions]);
    } on Object {
      // History is a safety net; a failed snapshot never blocks saving.
    }
  }

  /// Snapshots of [path], newest first.
  Future<List<HistoryRevision>> revisions(String path) async {
    final folder = _folderOf(path);
    if (!await folder.exists()) return const [];
    final result = <HistoryRevision>[];
    await for (final entity in folder.list()) {
      if (entity is! File) continue;
      final name = p.basenameWithoutExtension(entity.path);
      final micros = int.tryParse(name);
      if (micros == null) continue;
      result.add(
        HistoryRevision(DateTime.fromMicrosecondsSinceEpoch(micros), entity),
      );
    }
    result.sort((a, b) => b.time.compareTo(a.time));
    return result;
  }

  Future<void> _prune(Directory folder, List<HistoryRevision> older) async {
    final cutoff = DateTime.now().subtract(Duration(days: keepDays));
    for (var i = 0; i < older.length; i++) {
      final revision = older[i];
      if (revision.time.isBefore(cutoff) || i >= maxPerFile - 1) {
        try {
          await revision.file.delete();
        } on FileSystemException {
          // Already gone.
        }
      }
    }
  }
}

/// Unsaved edits written to disk every few seconds, so they survive a crash
/// (spec 044 §4.4 "hot-exit backups").
class BackupStore {
  BackupStore(this.directory, {this.delay = const Duration(seconds: 3)});

  final Directory directory;
  final Duration delay;
  Timer? _timer;

  File _fileOf(String path) =>
      File(p.join(directory.path, '${stableHash(_pathKey(path))}.json'));

  /// Writes the store's unsaved documents after [delay].
  void schedule(DocumentStore store) {
    _timer?.cancel();
    _timer = Timer(delay, () => writeNow(store));
  }

  Future<void> writeNow(DocumentStore store) async {
    _timer?.cancel();
    try {
      await directory.create(recursive: true);
      for (final document in store.dirtyDocuments) {
        await _fileOf(document.path).writeAsString(
          jsonEncode({
            'path': document.path,
            'text': document.text,
            'saved': DateTime.now().toIso8601String(),
          }),
        );
      }
    } on Object {
      // Best effort.
    }
  }

  void forget(String path) {
    try {
      final file = _fileOf(path);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Best effort.
    }
  }

  /// Backups left by a session that did not close normally.
  Future<List<({String path, String text, DateTime saved})>> pending() async {
    if (!await directory.exists()) return const [];
    final result = <({String path, String text, DateTime saved})>[];
    await for (final entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final json = jsonDecode(await entity.readAsString());
        if (json is Map &&
            json['path'] is String &&
            json['text'] is String &&
            json['saved'] is String) {
          result.add((
            path: json['path'] as String,
            text: json['text'] as String,
            saved: DateTime.tryParse(json['saved'] as String) ?? DateTime(0),
          ));
        }
      } on Object {
        // Skip a broken backup.
      }
    }
    return result;
  }

  void dispose() => _timer?.cancel();
}
