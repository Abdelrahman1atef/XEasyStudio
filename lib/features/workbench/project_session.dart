import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../src/lsp/dart_language_service.dart';
import '../../src/lsp/lsp_types.dart';
import '../../src/run/output_links.dart';
import '../../src/run/run_configuration.dart';
import '../../src/run/tasks.dart';
import '../../src/run/test_runner.dart';
import '../../src/terminal/shell_integration.dart';
import '../../src/terminal/terminal_session.dart';
import '../../src/vcs/git_service.dart';
import '../../src/workbench/ide_services.dart';
import '../../src/workbench/ide_settings.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/documents.dart';
import '../../src/workspace/file_index.dart';
import '../../src/workspace/file_watcher.dart';
import '../../src/workspace/local_history.dart';
import '../../src/workspace/project_files.dart';
import '../../src/workspace/text_codec.dart';
import '../editor/editor_model.dart';

/// Everything that belongs to one open project (spec 044 §4.2): files,
/// documents, the analysis server, git, terminals, run configurations and
/// the editor tabs.
class ProjectSession {
  ProjectSession({
    required String root,
    required this.ide,
    required this.trusted,
  }) : files = ProjectFileService(root, launcher: ide.launcher) {
    final base = ide.configDirectory;
    final projectHash = stableHash(IdeSettings.projectKey(this.root));
    history = base == null
        ? null
        : LocalHistory(
            Directory(p.join(base, 'ide-history', projectHash)),
            keepDays: ide.settings.localHistoryDays,
          );
    backups = base == null
        ? null
        : BackupStore(Directory(p.join(base, 'ide-backups', projectHash)));
    documents = DocumentStore(files, history: history, backups: backups);
    index = FileIndex(this.root);
    watcher = ProjectWatcher(this.root);
    editors = EditorArea(documents);
    layout = WorkbenchLayout.fromJson(
      ide.settings.workbenchLayouts[IdeSettings.projectKey(this.root)],
    );
    language = DartLanguageService(
      launcher: ide.launcher,
      root: this.root,
      documents: documents,
      dartExecutable: () => ide.environment.dartExecutable,
      environment: () =>
          ide.environment.buildEnvironment(projectRoot: this.root),
    )..applyEdit = applyWorkspaceEdit;
    git = GitService(
      launcher: ide.launcher,
      root: this.root,
      gitExecutable: () => ide.environment.git?.path,
      environment: () =>
          ide.environment.buildEnvironment(projectRoot: this.root),
    );
    terminals = TerminalManager(
      workingDirectory: this.root,
      environment: () =>
          ide.environment.buildEnvironment(projectRoot: this.root),
      profiles: () => detectShells(
        environment: Platform.environment,
        gitBash: ide.environment.gitBash,
      ),
      defaultProfileId: ide.settings.terminalShell,
      prepare: (profile) => ide.settings.terminalShellIntegration
          ? integrateShell(
              profile,
              scriptDirectory: p.join(
                base ?? Directory.systemTemp.path,
                'terminal',
              ),
            )
          : null,
    );
    runConfigs = RunConfigStore(root: this.root, configDirectory: base);
    links = LinkResolver(this.root);
    documents.beforeSave.add(_formatOnSave);
  }

  final IdeServices ide;
  final ProjectFileService files;

  /// Trusted projects may run tools, the terminal and the analysis server;
  /// untrusted ones open in safe mode (spec 044 §4.4).
  bool trusted;

  String get root => files.root;
  String get name => p.basename(root);

  LocalHistory? history;
  BackupStore? backups;
  late final DocumentStore documents;
  late final FileIndex index;
  late final ProjectWatcher watcher;
  late final EditorArea editors;
  late final WorkbenchLayout layout;
  late final DartLanguageService language;
  late final GitService git;
  late final TerminalManager terminals;
  late final RunConfigStore runConfigs;
  late final LinkResolver links;

  /// Project scripts found on open (Makefile, melos, tool/).
  List<TaskDefinition> projectTasks = const [];

  /// The last test run.
  final ValueNotifier<TestSession?> tests = ValueNotifier(null);

  /// The run (a TaskRun or an xcross Job) the Run tool window shows.
  final ValueNotifier<Object?> runSelection = ValueNotifier(null);

  /// What the Find tool window shows (usages, find in files).
  final ValueNotifier<FindResults?> findResults = ValueNotifier(null);

  /// The open code editors, by tab key (for actions on the active editor).
  final Map<String, EditorHandle> editorHandles = {};

  /// The active code editor, if the active tab is one.
  EditorHandle? get activeEditor {
    final tab = editors.activeTab;
    return tab == null ? null : editorHandles[tab.key];
  }

  /// Bumped when files were added or removed (the tree reloads).
  final ValueNotifier<int> treeVersion = ValueNotifier(0);

  /// Paths whose contents changed outside the IDE (the tree and git react).
  final StreamController<FileChanges> _changes = StreamController.broadcast();
  Stream<FileChanges> get changes => _changes.stream;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _layoutSave;

  /// Why the project is in safe mode.
  static const safeModeReason =
      'This project is in safe mode. Trust it to run tools, the terminal and '
      'the Dart analysis server.';

  Future<void> start() async {
    layout.addListener(_saveLayoutSoon);
    watcher.start();
    _subscriptions
      ..add(watcher.changes.listen(_onFileChanges))
      ..add(watcher.gitChanges.listen((_) => git.scheduleRefresh()))
      ..add(
        documents.events.listen((event) {
          if (event.kind == DocumentEventKind.saved) git.scheduleRefresh();
        }),
      );
    unawaited(index.scan());
    unawaited(git.refresh());
    unawaited(runConfigs.load());
    unawaited(_detectTasks());
    if (trusted) unawaited(language.start());
    await editors.restore(ide.settings.openFiles[IdeSettings.projectKey(root)]);
  }

  Future<void> _detectTasks() async {
    try {
      projectTasks = await detectProjectTasks(root);
    } on Object {
      projectTasks = const [];
    }
  }

  void _onFileChanges(FileChanges change) {
    if (change.structural) {
      index.scheduleRefresh();
      treeVersion.value++;
    }
    if (change.paths.any((path) => p.basename(path) == 'package_config.json')) {
      links.reset();
    }
    git.scheduleRefresh();
    unawaited(documents.checkExternalChanges());
    _changes.add(change);
  }

  /// Trusting turns safe mode off and starts the analysis server.
  Future<void> trust() async {
    if (trusted) return;
    trusted = true;
    ide.settings.trust(root);
    await language.start();
  }

  void _saveLayoutSoon() {
    _layoutSave?.cancel();
    _layoutSave = Timer(const Duration(milliseconds: 500), _persist);
  }

  void _persist() {
    final key = IdeSettings.projectKey(root);
    ide.settings.update((s) {
      s.workbenchLayouts = {...s.workbenchLayouts, key: layout.toJson()};
      s.openFiles = {...s.openFiles, key: editors.toJson()};
    });
  }

  Future<void> _formatOnSave(Document document) async {
    if (!ide.settings.formatOnSave ||
        !language.ready ||
        document.language != 'dart') {
      return;
    }
    final edits = await language.formatting(document.path);
    document.applyEdits([for (final e in edits) toRangeEdit(e)]);
  }

  /// An LSP edit as a document edit.
  static TextRangeEdit toRangeEdit(LspTextEdit edit) => TextRangeEdit(
    startLine: edit.range.start.line,
    startColumn: edit.range.start.character,
    endLine: edit.range.end.line,
    endColumn: edit.range.end.character,
    newText: edit.newText,
  );

  /// Applies a server edit: open documents get an undoable edit; other
  /// files are changed on disk, keeping their encoding and line endings.
  Future<bool> applyWorkspaceEdit(LspWorkspaceEdit edit) async {
    try {
      for (final entry in edit.changes.entries) {
        final path = uriToPath(entry.key);
        if (path == null || !files.contains(path)) continue;
        final edits = [for (final e in entry.value) toRangeEdit(e)];
        final open = documents.find(path);
        if (open != null) {
          open.applyEdits(edits);
          continue;
        }
        final decoded = await files.read(path);
        final text = applyEditsToText(decoded.text, edits);
        await files.write(
          path,
          text,
          encoding: decoded.encoding,
          lineEnding: decoded.lineEnding,
        );
      }
      return true;
    } on Object {
      return false;
    }
  }

  /// [text] with non-overlapping [edits] applied (public for tests).
  static String applyEditsToText(String text, List<TextRangeEdit> edits) {
    final lineStarts = <int>[0];
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) lineStarts.add(i + 1);
    }
    int offset(int line, int column) {
      if (line >= lineStarts.length) return text.length;
      final start = lineStarts[line];
      final end = line + 1 < lineStarts.length
          ? lineStarts[line + 1] - 1
          : text.length;
      return (start + column).clamp(start, end);
    }

    final sorted = [...edits]
      ..sort(
        (a, b) => offset(
          b.startLine,
          b.startColumn,
        ).compareTo(offset(a.startLine, a.startColumn)),
      );
    var result = text;
    for (final e in sorted) {
      result = result.replaceRange(
        offset(e.startLine, e.startColumn),
        offset(e.endLine, e.endColumn),
        e.newText,
      );
    }
    return result;
  }

  /// Text of the project's `pubspec.yaml`, or `null`.
  String? get pubspecText {
    final file = File(p.join(root, 'pubspec.yaml'));
    try {
      return file.existsSync()
          ? TextCodec.decode(file.readAsBytesSync()).text
          : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> dispose() async {
    _layoutSave?.cancel();
    _persist();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await language.stop();
    await backups?.writeNow(documents);
    backups?.dispose();
    await watcher.dispose();
    terminals.dispose();
    language.dispose();
    git.dispose();
    editors.dispose();
    documents.dispose();
    index.dispose();
    layout.dispose();
    runConfigs.dispose();
    tests.dispose();
    findResults.dispose();
    runSelection.dispose();
    treeVersion.dispose();
    await _changes.close();
  }
}

/// One hit in the Find tool window.
class FindHit {
  const FindHit({
    required this.path,
    required this.line,
    required this.column,
    this.length = 0,
    this.preview = '',
  });

  final String path;

  /// 0-based.
  final int line;
  final int column;
  final int length;
  final String preview;
}

/// A list of hits with a title ("Usages of build", "Find "x" in project").
class FindResults {
  const FindResults(this.title, this.hits, {this.note});
  final String title;
  final List<FindHit> hits;

  /// "Showing the first 5000 matches", a regex error…
  final String? note;
}

/// What actions can ask of the active code editor.
abstract interface class EditorHandle {
  void focus();
  void find({bool replace = false});
  void triggerCompletion();
  Future<void> quickFix();
  Future<void> quickDoc();
  Future<void> parameterInfo();
  Future<void> toggleAnnotate();
  bool get annotating;
}
