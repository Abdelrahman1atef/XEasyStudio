import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';

import 'local_history.dart';
import 'project_files.dart';
import 'text_codec.dart';

/// The language of a file, by name (for highlighting and the analysis server).
String languageOf(String path) {
  final name = p.basename(path).toLowerCase();
  switch (name) {
    case 'podfile' || 'gemfile' || 'fastfile' || 'appfile':
      return 'ruby';
    case 'makefile':
      return 'makefile';
    case 'cmakelists.txt':
      return 'cmake';
    case 'dockerfile':
      return 'dockerfile';
  }
  if (name.startsWith('.env')) return 'properties';
  return switch (p.extension(name)) {
    '.dart' => 'dart',
    '.yaml' || '.yml' => 'yaml',
    '.json' || '.arb' => 'json',
    '.swift' => 'swift',
    '.m' || '.mm' || '.h' => 'objectivec',
    '.kt' || '.kts' => 'kotlin',
    '.java' => 'java',
    '.xml' ||
    '.plist' ||
    '.entitlements' ||
    '.storyboard' ||
    '.xib' ||
    '.xcscheme' ||
    '.html' ||
    '.svg' => 'xml',
    '.gradle' => 'gradle',
    '.rb' || '.podspec' => 'ruby',
    '.md' => 'markdown',
    '.sh' || '.bash' || '.zsh' => 'bash',
    '.ps1' || '.psm1' => 'powershell',
    '.bat' || '.cmd' => 'dos',
    '.js' || '.mjs' => 'javascript',
    '.ts' => 'typescript',
    '.css' => 'css',
    '.c' || '.cc' || '.cpp' || '.hpp' => 'cpp',
    '.cmake' => 'cmake',
    '.properties' || '.ini' || '.toml' => 'properties',
    '.sql' => 'sql',
    '.pbxproj' => 'plaintext',
    _ => 'plaintext',
  };
}

/// Files the editor shows as images instead of text.
bool isImagePath(String path) => const {
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.bmp',
  '.ico',
}.contains(p.extension(path).toLowerCase());

/// One open file: its text (in an editor controller), how to write it back,
/// and whether it has unsaved changes (spec 044 §3.1).
class Document extends ChangeNotifier {
  Document({
    required this.path,
    required DecodedText decoded,
    this.readOnly = false,
    this._diskModified,
    this._diskSize,
  }) : encoding = decoded.encoding,
       lineEnding = decoded.lineEnding,
       _savedText = decoded.text {
    controller = CodeLineEditingController(
      codeLines: decoded.text.codeLines,
      spanBuilder: _buildSpan,
    );
    _lines = controller.codeLines;
    controller.addListener(_onValue);
  }

  final String path;
  late final CodeLineEditingController controller;

  /// Decorates a highlighted line (error underlines); set by the editor.
  CodeLineSpanBuilder? decorator;

  TextSpan _buildSpan({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
  }) =>
      decorator?.call(
        context: context,
        index: index,
        codeLine: codeLine,
        textSpan: textSpan,
        style: style,
      ) ??
      textSpan;
  TextEncodingKind encoding;
  LineEnding lineEnding;
  final bool readOnly;

  String get language => languageOf(path);
  String get name => p.basename(path);

  String _savedText;
  DateTime? _diskModified;
  int? _diskSize;
  late CodeLines _lines;
  bool? _dirtyCache;

  /// Increases with every text change (for the analysis server).
  int version = 1;

  /// The file changed on disk while this copy had unsaved edits.
  bool externalChange = false;

  /// Called by the store for every text change.
  void Function(Document document)? onTextChanged;

  String get text => controller.text;
  String get savedText => _savedText;

  bool get dirty =>
      _formatChanged || (_dirtyCache ??= controller.text != _savedText);

  /// Line endings or encoding changed: the file needs saving.
  bool _formatChanged = false;

  /// Saves with [ending] from now on (marks the document changed).
  void setLineEnding(LineEnding ending) {
    if (ending == lineEnding) return;
    lineEnding = ending;
    _formatChanged = true;
    notifyListeners();
  }

  /// Saves as [kind] from now on (marks the document changed).
  void setEncoding(TextEncodingKind kind) {
    if (kind == encoding) return;
    encoding = kind;
    _formatChanged = true;
    notifyListeners();
  }

  /// The caret: 0-based line and column.
  ({int line, int column}) get caret {
    final s = controller.selection;
    return (line: s.extentIndex, column: s.extentOffset);
  }

  void _onValue() {
    final lines = controller.codeLines;
    if (identical(lines, _lines)) return;
    _lines = lines;
    version++;
    _dirtyCache = null;
    notifyListeners();
    onTextChanged?.call(this);
  }

  /// Replaces the whole text (a reload). Undo history starts again.
  void resetText(String text, {DateTime? diskModified, int? diskSize}) {
    _savedText = text;
    _diskModified = diskModified;
    _diskSize = diskSize;
    externalChange = false;
    _formatChanged = false;
    final selection = controller.selection;
    controller.text = text;
    controller.clearHistory();
    final lastLine = controller.lineCount - 1;
    final line = selection.extentIndex.clamp(0, lastLine);
    controller.selection = CodeLineSelection.collapsed(
      index: line,
      offset: selection.extentOffset.clamp(
        0,
        controller.codeLines[line].length,
      ),
    );
    _dirtyCache = null;
    notifyListeners();
  }

  void markSaved({DateTime? diskModified, int? diskSize}) {
    _savedText = controller.text;
    _diskModified = diskModified;
    _diskSize = diskSize;
    externalChange = false;
    _formatChanged = false;
    _dirtyCache = false;
    notifyListeners();
  }

  /// Applies [edits] (0-based line/column ranges in the current text) as
  /// one undo step. Edits must not overlap. The caret stays where it was,
  /// or moves to [caretAfter].
  void applyEdits(
    List<TextRangeEdit> edits, {
    ({int line, int column})? caretAfter,
  }) {
    if (edits.isEmpty) return;
    final sorted = [...edits]
      ..sort((a, b) {
        final byLine = b.startLine.compareTo(a.startLine);
        return byLine != 0 ? byLine : b.startColumn.compareTo(a.startColumn);
      });
    final before = controller.selection;
    controller.runRevocableOp(() {
      for (final edit in sorted) {
        final lastLine = controller.lineCount - 1;
        int line(int l) => l.clamp(0, lastLine);
        int col(int l, int c) =>
            c.clamp(0, controller.codeLines[line(l)].length);
        controller.replaceSelection(
          edit.newText,
          CodeLineSelection(
            baseIndex: line(edit.startLine),
            baseOffset: col(edit.startLine, edit.startColumn),
            extentIndex: line(edit.endLine),
            extentOffset: col(edit.endLine, edit.endColumn),
          ),
        );
      }
    });
    final lastLine = controller.lineCount - 1;
    final line = (caretAfter?.line ?? before.extentIndex).clamp(0, lastLine);
    controller.selection = CodeLineSelection.collapsed(
      index: line,
      offset: (caretAfter?.column ?? before.extentOffset).clamp(
        0,
        controller.codeLines[line].length,
      ),
    );
  }

  /// Moves the caret to [line]:[column] (0-based) and selects [length].
  void select(int line, int column, [int length = 0]) {
    final lastLine = controller.lineCount - 1;
    final l = line.clamp(0, lastLine);
    final lineLength = controller.codeLines[l].length;
    final start = column.clamp(0, lineLength);
    final end = (column + length).clamp(0, lineLength);
    controller.selection = CodeLineSelection(
      baseIndex: l,
      baseOffset: start,
      extentIndex: l,
      extentOffset: end,
    );
    controller.makeCursorCenterIfInvisible();
  }

  bool _changedOnDisk(FileStat stat) =>
      stat.modified != _diskModified || stat.size != _diskSize;

  void _markExternalChange() {
    externalChange = true;
    notifyListeners();
  }

  @override
  void dispose() {
    controller.removeListener(_onValue);
    controller.dispose();
    super.dispose();
  }
}

/// A text change by 0-based line/column range.
class TextRangeEdit {
  const TextRangeEdit({
    required this.startLine,
    required this.startColumn,
    required this.endLine,
    required this.endColumn,
    required this.newText,
  });

  final int startLine;
  final int startColumn;
  final int endLine;
  final int endColumn;
  final String newText;
}

enum DocumentEventKind { opened, changed, saved, reloaded, closed }

class DocumentEvent {
  const DocumentEvent(this.kind, this.document);
  final DocumentEventKind kind;
  final Document document;
}

/// The open documents of one project.
class DocumentStore extends ChangeNotifier {
  DocumentStore(this.files, {this.history, this.backups});

  final ProjectFileService files;
  final LocalHistory? history;
  final BackupStore? backups;

  final Map<String, Document> _documents = {};
  final _events = StreamController<DocumentEvent>.broadcast(sync: true);

  /// Runs before each save (format on save); may edit the document.
  final List<Future<void> Function(Document document)> beforeSave = [];

  Stream<DocumentEvent> get events => _events.stream;
  List<Document> get documents => _documents.values.toList();
  List<Document> get dirtyDocuments =>
      _documents.values.where((d) => d.dirty).toList();

  String _key(String path) {
    final normalized = p.normalize(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  Document? find(String path) => _documents[_key(path)];

  /// Opens [path] (or returns the open copy). Throws for a binary file or
  /// one larger than [ProjectFileService.tooLargeBytes].
  Future<Document> open(String path) async {
    final absolute = files.checked(path);
    final existing = _documents[_key(absolute)];
    if (existing != null) return existing;
    final file = File(absolute);
    final stat = await file.stat();
    if (stat.size > ProjectFileService.tooLargeBytes) {
      throw FileTooLargeException(absolute, stat.size);
    }
    final decoded = await files.read(absolute);
    if (decoded.binary) throw BinaryFileException(absolute);
    final document = Document(
      path: absolute,
      decoded: decoded,
      readOnly: stat.size > ProjectFileService.readOnlyBytes,
      diskModified: stat.modified,
      diskSize: stat.size,
    );
    document.onTextChanged = _textChanged;
    _documents[_key(absolute)] = document;
    _events.add(DocumentEvent(DocumentEventKind.opened, document));
    notifyListeners();
    return document;
  }

  void _textChanged(Document document) {
    _events.add(DocumentEvent(DocumentEventKind.changed, document));
    backups?.schedule(this);
    notifyListeners();
  }

  /// Writes [document] to disk (after the [beforeSave] hooks).
  Future<void> save(Document document) async {
    if (document.readOnly) return;
    for (final hook in beforeSave) {
      try {
        await hook(document);
      } on Object {
        // A failed format never blocks the save.
      }
    }
    await files.write(
      document.path,
      document.text,
      encoding: document.encoding,
      lineEnding: document.lineEnding,
    );
    final stat = await File(document.path).stat();
    document.markSaved(diskModified: stat.modified, diskSize: stat.size);
    unawaited(history?.record(document.path, document.text));
    backups?.forget(document.path);
    _events.add(DocumentEvent(DocumentEventKind.saved, document));
    notifyListeners();
  }

  Future<void> saveAll() async {
    for (final document in dirtyDocuments) {
      await save(document);
    }
  }

  /// Forgets [document] (the caller asked about unsaved changes first).
  void close(Document document) {
    if (_documents.remove(_key(document.path)) == null) return;
    backups?.forget(document.path);
    _events.add(DocumentEvent(DocumentEventKind.closed, document));
    notifyListeners();
    // Let listeners finish with it this frame.
    scheduleMicrotask(document.dispose);
  }

  /// Loads [document] from disk again, dropping unsaved edits.
  Future<void> reload(Document document) async {
    final decoded = await files.read(document.path);
    final stat = await File(document.path).stat();
    document.encoding = decoded.encoding;
    document.lineEnding = decoded.lineEnding;
    document.resetText(
      decoded.text,
      diskModified: stat.modified,
      diskSize: stat.size,
    );
    backups?.forget(document.path);
    _events.add(DocumentEvent(DocumentEventKind.reloaded, document));
    notifyListeners();
  }

  /// Checks open files against the disk: clean copies reload quietly;
  /// copies with unsaved edits are marked [Document.externalChange].
  /// Returns the paths that were deleted on disk.
  Future<List<String>> checkExternalChanges() async {
    final deleted = <String>[];
    for (final document in documents) {
      final file = File(document.path);
      if (!await file.exists()) {
        deleted.add(document.path);
        continue;
      }
      final stat = await file.stat();
      if (!document._changedOnDisk(stat)) continue;
      if (document.dirty) {
        if (!document.externalChange) {
          document._markExternalChange();
          notifyListeners();
        }
      } else {
        try {
          await reload(document);
        } on Object {
          // Unreadable for now (a tool is writing it); try again later.
        }
      }
    }
    return deleted;
  }

  /// Text of open documents with unsaved edits, by project-relative path.
  Map<String, String> unsavedTexts() => {
    for (final d in dirtyDocuments) files.relative(d.path): d.text,
  };

  @override
  void dispose() {
    for (final document in _documents.values) {
      document.dispose();
    }
    _documents.clear();
    _events.close();
    super.dispose();
  }
}

class FileTooLargeException implements Exception {
  FileTooLargeException(this.path, this.size);
  final String path;
  final int size;

  @override
  String toString() =>
      'This file is ${(size / (1024 * 1024)).toStringAsFixed(1)} MB, too large '
      'to open here. Open it in another editor.';
}

class BinaryFileException implements Exception {
  BinaryFileException(this.path);
  final String path;

  @override
  String toString() => 'This file is not text.';
}
