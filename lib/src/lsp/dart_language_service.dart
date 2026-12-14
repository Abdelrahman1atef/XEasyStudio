import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../product.dart';
import '../workbench/tool_launcher.dart';
import '../workspace/documents.dart';
import 'json_rpc.dart';
import 'lsp_types.dart';

enum LanguageServerState { stopped, starting, ready, failed }

/// The Dart analysis server over LSP (spec 044 §3.2): it runs
/// `dart language-server` from the project's SDK, keeps open documents in
/// sync and answers editor questions. It is not bundled (D7).
class DartLanguageService extends ChangeNotifier {
  DartLanguageService({
    required this.launcher,
    required this.root,
    required this.documents,
    required this._dartExecutable,
    this._environment,
    this.syncDelay = const Duration(milliseconds: 60),
  });

  final ToolLauncher launcher;
  final String root;
  final DocumentStore documents;
  final String? Function() _dartExecutable;
  final Map<String, String> Function()? _environment;
  final Duration syncDelay;

  LanguageServerState _state = LanguageServerState.stopped;
  LanguageServerState get state => _state;
  bool get ready => _state == LanguageServerState.ready;

  /// The server is analysing (from `$/analyzerStatus`).
  bool analyzing = false;

  /// Why the server is not running.
  String? problem;

  /// Recent messages the server showed (newest last).
  final List<String> messages = [];

  ToolProcess? _process;
  JsonRpcConnection? _connection;
  StreamSubscription<DocumentEvent>? _documentEvents;

  /// Text the server has, by document path key.
  final Map<String, String> _synced = {};
  final Map<String, int> _versions = {};
  final Set<Document> _pendingSync = {};
  Timer? _syncTimer;

  final Map<String, List<LspDiagnostic>> _diagnostics = {};

  /// The file path as the server sent it, by key (for display).
  final Map<String, String> _paths = {};
  final Map<String, FlutterOutline> _outlines = {};

  /// Applies an edit the server asks for (`workspace/applyEdit`, refactors).
  Future<bool> Function(LspWorkspaceEdit edit)? applyEdit;

  /// Files whose diagnostics changed, for listeners that track one file.
  final _diagnosticsChanged = StreamController<String>.broadcast();
  Stream<String> get diagnosticsChanged => _diagnosticsChanged.stream;

  static const _syncedLanguages = {'dart', 'yaml'};

  String _key(String path) {
    final normalized = p.normalize(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// Whether the server takes part in [document] (Dart files, `pubspec.yaml`
  /// and `analysis_options.yaml`).
  bool handles(String path) {
    final language = languageOf(path);
    if (!_syncedLanguages.contains(language)) return false;
    if (language == 'yaml') {
      final name = p.basename(path).toLowerCase();
      return name == 'pubspec.yaml' || name == 'analysis_options.yaml';
    }
    return true;
  }

  List<LspDiagnostic> diagnosticsOf(String path) =>
      _diagnostics[_key(path)] ?? const [];

  /// Every file with diagnostics: path → list.
  Map<String, List<LspDiagnostic>> get allDiagnostics => {
    for (final entry in _diagnostics.entries)
      if (entry.value.isNotEmpty) _paths[entry.key] ?? entry.key: entry.value,
  };

  int count(DiagnosticSeverity severity) => _diagnostics.values.fold(
    0,
    (sum, list) => sum + list.where((d) => d.severity == severity).length,
  );

  FlutterOutline? outlineOf(String path) => _outlines[_key(path)];

  Future<void> start() async {
    if (_state == LanguageServerState.starting ||
        _state == LanguageServerState.ready) {
      return;
    }
    final dart = _dartExecutable();
    if (dart == null) {
      _fail(
        'No Dart SDK found. Choose the Flutter SDK in Settings → Environment.',
      );
      return;
    }
    _state = LanguageServerState.starting;
    problem = null;
    notifyListeners();
    try {
      final process = await launcher.start(
        dart,
        [
          'language-server',
          '--protocol=lsp',
          '--client-id=${productName.toLowerCase().replaceAll(' ', '-')}',
          '--client-version=1',
        ],
        workingDirectory: root,
        environment: _environment?.call() ?? const {},
      );
      _process = process;
      final connection = JsonRpcConnection(
        process,
        onRequest: _onServerRequest,
      );
      _connection = connection;
      connection.notifications.listen(_onNotification);
      unawaited(process.exitCode.then(_onExit));
      await connection.request(
        'initialize',
        _initializeParams(process.pid),
        timeout: const Duration(seconds: 60),
      );
      connection.notify('initialized', <String, Object?>{});
      _state = LanguageServerState.ready;
      notifyListeners();
      _documentEvents = documents.events.listen(_onDocumentEvent);
      for (final document in documents.documents) {
        _open(document);
      }
    } on Object catch (e) {
      _fail('The Dart analysis server did not start: $e');
      await _process?.kill();
    }
  }

  void _fail(String reason) {
    _state = LanguageServerState.failed;
    problem = reason;
    analyzing = false;
    notifyListeners();
  }

  void _onExit(int code) {
    if (_state == LanguageServerState.stopped) return;
    _documentEvents?.cancel();
    _documentEvents = null;
    _synced.clear();
    _fail(
      'The Dart analysis server stopped (exit code $code). Restart it from '
      'the Code menu.',
    );
  }

  Future<void> stop() async {
    final connection = _connection;
    _state = LanguageServerState.stopped;
    await _documentEvents?.cancel();
    _documentEvents = null;
    _syncTimer?.cancel();
    if (connection != null && !connection.closed) {
      try {
        await connection.request(
          'shutdown',
          null,
          timeout: const Duration(seconds: 3),
        );
        connection.notify('exit', null);
      } on Object {
        // It is being killed below anyway.
      }
      await connection.close();
    }
    await _process?.kill();
    _process = null;
    _connection = null;
    _synced.clear();
    _versions.clear();
    _diagnostics.clear();
    _outlines.clear();
    analyzing = false;
    notifyListeners();
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  Map<String, Object?> _initializeParams(int pid) => {
    'processId': pid,
    'clientInfo': {'name': productName},
    'rootUri': fileUri(root),
    'workspaceFolders': [
      {'uri': fileUri(root), 'name': p.basename(root)},
    ],
    'capabilities': {
      'workspace': {
        'applyEdit': true,
        'workspaceEdit': {'documentChanges': true},
        'configuration': true,
        'symbol': <String, Object?>{},
      },
      'textDocument': {
        'synchronization': {'didSave': true},
        'completion': {
          'completionItem': {
            'snippetSupport': false,
            'documentationFormat': ['markdown', 'plaintext'],
            'deprecatedSupport': true,
            'resolveSupport': {
              'properties': ['documentation', 'detail', 'additionalTextEdits'],
            },
          },
        },
        'hover': {
          'contentFormat': ['markdown', 'plaintext'],
        },
        'signatureHelp': {
          'signatureInformation': {
            'documentationFormat': ['markdown', 'plaintext'],
          },
        },
        'definition': {'linkSupport': false},
        'references': <String, Object?>{},
        'rename': {'prepareSupport': true},
        'formatting': <String, Object?>{},
        'documentSymbol': {'hierarchicalDocumentSymbolSupport': true},
        'codeAction': {
          'codeActionLiteralSupport': {
            'codeActionKind': {
              'valueSet': [
                '',
                'quickfix',
                'refactor',
                'refactor.extract',
                'refactor.inline',
                'refactor.rewrite',
                'source',
                'source.organizeImports',
                'source.fixAll',
              ],
            },
          },
        },
        'publishDiagnostics': {'relatedInformation': false},
      },
      'window': {'workDoneProgress': true},
    },
    'initializationOptions': {
      'flutterOutline': true,
      'onlyAnalyzeProjectsWithOpenFiles': false,
      'suggestFromUnimportedLibraries': true,
      'closingLabels': false,
      'outline': false,
    },
  };

  Future<Object?> _onServerRequest(String method, Object? params) async {
    switch (method) {
      case 'workspace/configuration':
        final items = params is Map && params['items'] is List
            ? params['items'] as List
            : const [];
        return [for (final _ in items) <String, Object?>{}];
      case 'workspace/applyEdit':
        final edit = LspWorkspaceEdit.fromJson(
          params is Map ? params['edit'] : null,
        );
        final applied = await applyEdit?.call(edit) ?? false;
        return {'applied': applied};
      case 'window/workDoneProgress/create' ||
          'client/registerCapability' ||
          'client/unregisterCapability':
        return null;
      case 'window/showMessageRequest':
        _message(params);
        return null;
      default:
        return null;
    }
  }

  void _onNotification(LspNotification notification) {
    final params = notification.params;
    switch (notification.method) {
      case 'textDocument/publishDiagnostics':
        if (params is! Map) return;
        final path = uriToPath('${params['uri']}');
        if (path == null) return;
        final list = params['diagnostics'] is List
            ? [
                for (final d in params['diagnostics'] as List)
                  LspDiagnostic.fromJson(d),
              ]
            : <LspDiagnostic>[];
        list.sort((a, b) {
          final bySeverity = a.severity.index.compareTo(b.severity.index);
          return bySeverity != 0
              ? bySeverity
              : a.range.start.line.compareTo(b.range.start.line);
        });
        final key = _key(path);
        if (list.isEmpty) {
          _diagnostics.remove(key);
          _paths.remove(key);
        } else {
          _diagnostics[key] = list;
          _paths[key] = path;
        }
        _diagnosticsChanged.add(key);
        notifyListeners();
      case 'dart/textDocument/publishFlutterOutline':
        if (params is! Map) return;
        final path = uriToPath('${params['uri']}');
        if (path == null) return;
        _outlines[_key(path)] = FlutterOutline.fromJson(params['outline']);
        notifyListeners();
      case r'$/analyzerStatus':
        if (params is Map && params['isAnalyzing'] is bool) {
          analyzing = params['isAnalyzing'] as bool;
          notifyListeners();
        }
      case 'window/showMessage' || 'window/logMessage':
        if (notification.method == 'window/showMessage') _message(params);
    }
  }

  void _message(Object? params) {
    if (params is! Map || params['message'] is! String) return;
    messages.add(params['message'] as String);
    if (messages.length > 20) messages.removeAt(0);
    notifyListeners();
  }

  // ---------------------------------------------------------------- sync

  void _onDocumentEvent(DocumentEvent event) {
    final document = event.document;
    if (!handles(document.path)) return;
    switch (event.kind) {
      case DocumentEventKind.opened:
        _open(document);
      case DocumentEventKind.changed || DocumentEventKind.reloaded:
        _pendingSync.add(document);
        _syncTimer?.cancel();
        _syncTimer = Timer(syncDelay, flush);
      case DocumentEventKind.saved:
        flush();
        _connection?.notify('textDocument/didSave', {
          'textDocument': {'uri': fileUri(document.path)},
        });
      case DocumentEventKind.closed:
        _pendingSync.remove(document);
        final key = _key(document.path);
        if (_synced.remove(key) != null) {
          _connection?.notify('textDocument/didClose', {
            'textDocument': {'uri': fileUri(document.path)},
          });
        }
    }
  }

  void _open(Document document) {
    final connection = _connection;
    if (connection == null || !handles(document.path)) return;
    final key = _key(document.path);
    if (_synced.containsKey(key)) return;
    final text = document.text;
    _synced[key] = text;
    _versions[key] = document.version;
    connection.notify('textDocument/didOpen', {
      'textDocument': {
        'uri': fileUri(document.path),
        'languageId': document.language,
        'version': document.version,
        'text': text,
      },
    });
  }

  /// Sends pending text changes now (called before every request).
  void flush() {
    _syncTimer?.cancel();
    final connection = _connection;
    if (connection == null) return;
    for (final document in _pendingSync) {
      final key = _key(document.path);
      final before = _synced[key];
      if (before == null) {
        _open(document);
        continue;
      }
      final after = document.text;
      if (after == before) continue;
      final change = computeChange(before, after);
      _synced[key] = after;
      final version = (_versions[key] ?? 0) + 1;
      _versions[key] = version;
      connection.notify('textDocument/didChange', {
        'textDocument': {'uri': fileUri(document.path), 'version': version},
        'contentChanges': [change],
      });
    }
    _pendingSync.clear();
  }

  /// One incremental change turning [before] into [after]: the differing
  /// middle between the common prefix and suffix (public for tests).
  static Map<String, Object?> computeChange(String before, String after) {
    var start = 0;
    final minLength = before.length < after.length
        ? before.length
        : after.length;
    while (start < minLength &&
        before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    var endBefore = before.length;
    var endAfter = after.length;
    while (endBefore > start &&
        endAfter > start &&
        before.codeUnitAt(endBefore - 1) == after.codeUnitAt(endAfter - 1)) {
      endBefore--;
      endAfter--;
    }
    return {
      'range': LspRange(
        positionAt(before, start),
        positionAt(before, endBefore),
      ).toJson(),
      'text': after.substring(start, endAfter),
    };
  }

  /// The line/character of [offset] in [text].
  static LspPosition positionAt(String text, int offset) {
    var line = 0;
    var lineStart = 0;
    for (var i = 0; i < offset && i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) {
        line++;
        lineStart = i + 1;
      }
    }
    return LspPosition(line, offset - lineStart);
  }

  // ------------------------------------------------------------ requests

  Future<Object?> _request(String method, Object? params, {Duration? timeout}) {
    final connection = _connection;
    if (connection == null || !ready) {
      return Future.error(
        LspException(
          -32099,
          problem ?? 'The Dart analysis server is not running.',
        ),
      );
    }
    flush();
    return connection.request(
      method,
      params,
      timeout: timeout ?? const Duration(seconds: 20),
    );
  }

  Map<String, Object?> _at(String path, int line, int character) => {
    'textDocument': {'uri': fileUri(path)},
    'position': LspPosition(line, character).toJson(),
  };

  /// Completion at [line]:[character]; `incomplete` means typing more
  /// should ask again.
  Future<({List<LspCompletionItem> items, bool incomplete})> completion(
    String path,
    int line,
    int character,
  ) async {
    final result = await _request(
      'textDocument/completion',
      _at(path, line, character),
    );
    if (result is List) {
      return (
        items: [for (final i in result) LspCompletionItem.fromJson(i)],
        incomplete: false,
      );
    }
    if (result is Map) {
      final items = result['items'] is List
          ? result['items'] as List
          : const [];
      return (
        items: [for (final i in items) LspCompletionItem.fromJson(i)],
        incomplete: result['isIncomplete'] == true,
      );
    }
    return (items: const <LspCompletionItem>[], incomplete: false);
  }

  Future<LspCompletionItem> resolveCompletion(LspCompletionItem item) async {
    try {
      final result = await _request('completionItem/resolve', item.raw);
      return LspCompletionItem.fromJson(result);
    } on Object {
      return item;
    }
  }

  Future<({String text, LspRange? range})?> hover(
    String path,
    int line,
    int character,
  ) async {
    final result = await _request(
      'textDocument/hover',
      _at(path, line, character),
    );
    if (result is! Map) return null;
    final text = markupText(result['contents']);
    if (text == null || text.trim().isEmpty) return null;
    return (
      text: text,
      range: result['range'] == null
          ? null
          : LspRange.fromJson(result['range']),
    );
  }

  Future<LspSignatureHelp?> signatureHelp(
    String path,
    int line,
    int character,
  ) async => LspSignatureHelp.fromJson(
    await _request('textDocument/signatureHelp', _at(path, line, character)),
  );

  List<LspLocation> _locations(Object? result) {
    if (result is List) {
      return [for (final l in result) LspLocation.fromJson(l)];
    }
    if (result is Map) return [LspLocation.fromJson(result)];
    return const [];
  }

  Future<List<LspLocation>> definition(
    String path,
    int line,
    int character,
  ) async => _locations(
    await _request('textDocument/definition', _at(path, line, character)),
  );

  Future<List<LspLocation>> references(
    String path,
    int line,
    int character,
  ) async => _locations(
    await _request('textDocument/references', {
      ..._at(path, line, character),
      'context': {'includeDeclaration': true},
    }, timeout: const Duration(seconds: 60)),
  );

  /// The range and current name to rename, or `null` when renaming is not
  /// possible here.
  Future<({LspRange range, String placeholder})?> prepareRename(
    String path,
    int line,
    int character,
  ) async {
    final result = await _request(
      'textDocument/prepareRename',
      _at(path, line, character),
    );
    if (result is! Map) return null;
    if (result['range'] != null) {
      return (
        range: LspRange.fromJson(result['range']),
        placeholder: '${result['placeholder'] ?? ''}',
      );
    }
    if (result['start'] != null) {
      return (range: LspRange.fromJson(result), placeholder: '');
    }
    return null;
  }

  Future<LspWorkspaceEdit?> rename(
    String path,
    int line,
    int character,
    String newName,
  ) async {
    final result = await _request('textDocument/rename', {
      ..._at(path, line, character),
      'newName': newName,
    }, timeout: const Duration(seconds: 60));
    return result == null ? null : LspWorkspaceEdit.fromJson(result);
  }

  Future<List<LspTextEdit>> formatting(String path, {int tabSize = 2}) async {
    final result = await _request('textDocument/formatting', {
      'textDocument': {'uri': fileUri(path)},
      'options': {'tabSize': tabSize, 'insertSpaces': true},
    });
    return result is List
        ? [for (final e in result) LspTextEdit.fromJson(e)]
        : const [];
  }

  Future<List<LspCodeAction>> codeActions(
    String path,
    LspRange range, {
    List<LspDiagnostic> diagnostics = const [],
    List<String>? only,
  }) async {
    final result = await _request('textDocument/codeAction', {
      'textDocument': {'uri': fileUri(path)},
      'range': range.toJson(),
      'context': {
        'diagnostics': [for (final d in diagnostics) d.raw],
        'only': ?only,
      },
    });
    return result is List
        ? [for (final a in result) LspCodeAction.fromJson(a)]
        : const [];
  }

  /// Runs a server command (a refactor); the server then asks to apply the
  /// edit through [applyEdit].
  Future<void> executeCommand(LspCommand command) async {
    await _request('workspace/executeCommand', {
      'command': command.command,
      'arguments': command.arguments,
    }, timeout: const Duration(seconds: 60));
  }

  Future<List<LspSymbol>> documentSymbols(String path) async {
    final result = await _request('textDocument/documentSymbol', {
      'textDocument': {'uri': fileUri(path)},
    });
    return result is List
        ? [for (final s in result) LspSymbol.fromJson(s)]
        : const [];
  }

  Future<List<LspSymbol>> workspaceSymbols(String query) async {
    final result = await _request('workspace/symbol', {'query': query});
    return result is List
        ? [for (final s in result) LspSymbol.fromJson(s)]
        : const [];
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    _diagnosticsChanged.close();
    super.dispose();
  }
}
