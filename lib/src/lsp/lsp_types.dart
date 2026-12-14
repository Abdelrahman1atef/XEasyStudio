/// The small part of the Language Server Protocol the IDE uses, as typed
/// values. Unknown fields are ignored; missing ones get safe defaults.
library;

import 'dart:io';

T? _as<T>(Object? value) => value is T ? value : null;
Map<String, Object?> _map(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const {};
List<Object?> _list(Object? value) => value is List ? value : const [];
int _int(Object? value, [int fallback = 0]) =>
    value is int ? value : (value is num ? value.toInt() : fallback);

/// A `file:` URI for [path].
String fileUri(String path) =>
    Uri.file(path, windows: Platform.isWindows).toString();

/// The file path of a `file:` URI (`null` for other schemes).
String? uriToPath(String uri) {
  final parsed = Uri.tryParse(uri);
  if (parsed == null || parsed.scheme != 'file') return null;
  return parsed.toFilePath(windows: Platform.isWindows);
}

class LspPosition {
  const LspPosition(this.line, this.character);
  factory LspPosition.fromJson(Object? json) {
    final m = _map(json);
    return LspPosition(_int(m['line']), _int(m['character']));
  }

  final int line;
  final int character;

  Map<String, Object?> toJson() => {'line': line, 'character': character};

  bool isBefore(LspPosition other) =>
      line < other.line || (line == other.line && character < other.character);
}

class LspRange {
  const LspRange(this.start, this.end);
  factory LspRange.fromJson(Object? json) {
    final m = _map(json);
    return LspRange(
      LspPosition.fromJson(m['start']),
      LspPosition.fromJson(m['end']),
    );
  }

  final LspPosition start;
  final LspPosition end;

  Map<String, Object?> toJson() => {
    'start': start.toJson(),
    'end': end.toJson(),
  };

  bool containsLine(int line) => line >= start.line && line <= end.line;
}

class LspLocation {
  const LspLocation(this.uri, this.range);
  factory LspLocation.fromJson(Object? json) {
    final m = _map(json);
    // LocationLink uses targetUri / targetSelectionRange.
    if (m.containsKey('targetUri')) {
      return LspLocation(
        _as<String>(m['targetUri']) ?? '',
        LspRange.fromJson(m['targetSelectionRange'] ?? m['targetRange']),
      );
    }
    return LspLocation(
      _as<String>(m['uri']) ?? '',
      LspRange.fromJson(m['range']),
    );
  }

  final String uri;
  final LspRange range;

  String? get path => uriToPath(uri);
}

enum DiagnosticSeverity {
  error,
  warning,
  information,
  hint;

  static DiagnosticSeverity fromLsp(Object? value) => switch (value) {
    1 => error,
    2 => warning,
    3 => information,
    4 => hint,
    _ => error,
  };
}

class LspDiagnostic {
  const LspDiagnostic({
    required this.range,
    required this.severity,
    required this.message,
    this.code,
    this.source,
    this.raw = const {},
  });

  factory LspDiagnostic.fromJson(Object? json) {
    final m = _map(json);
    return LspDiagnostic(
      range: LspRange.fromJson(m['range']),
      severity: DiagnosticSeverity.fromLsp(m['severity']),
      message: _as<String>(m['message']) ?? '',
      code: m['code']?.toString(),
      source: _as<String>(m['source']),
      raw: m,
    );
  }

  final LspRange range;
  final DiagnosticSeverity severity;
  final String message;
  final String? code;
  final String? source;

  /// The original JSON, sent back with code-action requests.
  final Map<String, Object?> raw;
}

class LspTextEdit {
  const LspTextEdit(this.range, this.newText);
  factory LspTextEdit.fromJson(Object? json) {
    final m = _map(json);
    // InsertReplaceEdit has insert/replace ranges instead of range.
    final range = m['range'] ?? m['replace'] ?? m['insert'];
    return LspTextEdit(
      LspRange.fromJson(range),
      _as<String>(m['newText']) ?? '',
    );
  }

  final LspRange range;
  final String newText;
}

/// Text edits by file URI.
class LspWorkspaceEdit {
  const LspWorkspaceEdit(this.changes);

  factory LspWorkspaceEdit.fromJson(Object? json) {
    final m = _map(json);
    final changes = <String, List<LspTextEdit>>{};
    for (final entry in _map(m['changes']).entries) {
      changes[entry.key] = [
        for (final e in _list(entry.value)) LspTextEdit.fromJson(e),
      ];
    }
    for (final change in _list(m['documentChanges'])) {
      final c = _map(change);
      final doc = _map(c['textDocument']);
      final uri = _as<String>(doc['uri']);
      if (uri == null) continue; // A create/rename/delete file operation.
      (changes[uri] ??= []).addAll([
        for (final e in _list(c['edits'])) LspTextEdit.fromJson(e),
      ]);
    }
    return LspWorkspaceEdit(changes);
  }

  final Map<String, List<LspTextEdit>> changes;

  bool get isEmpty => changes.values.every((edits) => edits.isEmpty);
  int get fileCount => changes.length;
}

class LspCommand {
  const LspCommand(this.title, this.command, this.arguments);
  factory LspCommand.fromJson(Object? json) {
    final m = _map(json);
    return LspCommand(
      _as<String>(m['title']) ?? '',
      _as<String>(m['command']) ?? '',
      _list(m['arguments']),
    );
  }

  final String title;
  final String command;
  final List<Object?> arguments;

  Map<String, Object?> toJson() => {
    'title': title,
    'command': command,
    'arguments': arguments,
  };
}

/// LSP completion item kinds the UI shows icons for.
enum CompletionKind {
  text,
  method,
  function,
  constructor,
  field,
  variable,
  classKind,
  interface,
  module,
  property,
  unit,
  value,
  enumKind,
  keyword,
  snippet,
  color,
  file,
  reference,
  folder,
  enumMember,
  constant,
  struct,
  event,
  operator,
  typeParameter;

  static CompletionKind fromLsp(Object? value) {
    final index = _int(value, 1) - 1;
    return index >= 0 && index < values.length ? values[index] : text;
  }
}

class LspCompletionItem {
  const LspCompletionItem({
    required this.label,
    required this.kind,
    this.detail,
    this.documentation,
    this.insertText,
    this.textEdit,
    this.additionalTextEdits = const [],
    this.sortText,
    this.filterText,
    this.deprecated = false,
    this.raw = const {},
  });

  factory LspCompletionItem.fromJson(Object? json) {
    final m = _map(json);
    final tags = _list(m['tags']);
    return LspCompletionItem(
      label: _as<String>(m['label']) ?? '',
      kind: CompletionKind.fromLsp(m['kind']),
      detail: _as<String>(m['detail']),
      documentation: markupText(m['documentation']),
      insertText: _as<String>(m['insertText']),
      textEdit: m['textEdit'] == null
          ? null
          : LspTextEdit.fromJson(m['textEdit']),
      additionalTextEdits: [
        for (final e in _list(m['additionalTextEdits']))
          LspTextEdit.fromJson(e),
      ],
      sortText: _as<String>(m['sortText']),
      filterText: _as<String>(m['filterText']),
      deprecated: m['deprecated'] == true || tags.contains(1),
      raw: m,
    );
  }

  final String label;
  final CompletionKind kind;
  final String? detail;
  final String? documentation;
  final String? insertText;
  final LspTextEdit? textEdit;
  final List<LspTextEdit> additionalTextEdits;
  final String? sortText;
  final String? filterText;
  final bool deprecated;

  /// The original JSON, for `completionItem/resolve`.
  final Map<String, Object?> raw;

  /// What typing filters on.
  String get filter => filterText ?? label;

  /// The text to insert when there is no [textEdit].
  String get text => _stripSnippet(insertText ?? label);
}

/// Removes `${1:name}` / `$0` snippet markers, keeping placeholder text.
String _stripSnippet(String text) => text
    .replaceAllMapped(RegExp(r'\$\{\d+:([^}]*)\}'), (m) => m[1]!)
    .replaceAll(RegExp(r'\$\{\d+\}|\$\d+'), '');

/// MarkupContent, MarkedString or a plain string as text.
String? markupText(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is Map) return _as<String>(value['value']);
  if (value is List) {
    return value.map(markupText).whereType<String>().join('\n\n');
  }
  return null;
}

class LspCodeAction {
  const LspCodeAction({
    required this.title,
    this.kind,
    this.edit,
    this.command,
    this.preferred = false,
    this.raw = const {},
  });

  /// A Command or a CodeAction.
  factory LspCodeAction.fromJson(Object? json) {
    final m = _map(json);
    if (m['command'] is String) {
      final command = LspCommand.fromJson(m);
      return LspCodeAction(title: command.title, command: command, raw: m);
    }
    return LspCodeAction(
      title: _as<String>(m['title']) ?? '',
      kind: _as<String>(m['kind']),
      edit: m['edit'] == null ? null : LspWorkspaceEdit.fromJson(m['edit']),
      command: m['command'] == null ? null : LspCommand.fromJson(m['command']),
      preferred: m['isPreferred'] == true,
      raw: m,
    );
  }

  final String title;
  final String? kind;
  final LspWorkspaceEdit? edit;
  final LspCommand? command;
  final bool preferred;
  final Map<String, Object?> raw;

  bool get isQuickFix => kind?.startsWith('quickfix') ?? false;
}

/// LSP symbol kinds (1-based in the protocol).
const symbolKindNames = [
  'file',
  'module',
  'namespace',
  'package',
  'class',
  'method',
  'property',
  'field',
  'constructor',
  'enum',
  'interface',
  'function',
  'variable',
  'constant',
  'string',
  'number',
  'boolean',
  'array',
  'object',
  'key',
  'null',
  'enumMember',
  'struct',
  'event',
  'operator',
  'typeParameter',
];

String symbolKindName(int kind) => kind >= 1 && kind <= symbolKindNames.length
    ? symbolKindNames[kind - 1]
    : 'symbol';

/// A DocumentSymbol (hierarchical) or a SymbolInformation (flat).
class LspSymbol {
  const LspSymbol({
    required this.name,
    required this.kind,
    required this.range,
    required this.selectionRange,
    this.detail,
    this.container,
    this.uri,
    this.children = const [],
  });

  factory LspSymbol.fromJson(Object? json) {
    final m = _map(json);
    if (m['location'] != null) {
      final location = LspLocation.fromJson(m['location']);
      return LspSymbol(
        name: _as<String>(m['name']) ?? '',
        kind: _int(m['kind'], 13),
        range: location.range,
        selectionRange: location.range,
        container: _as<String>(m['containerName']),
        uri: location.uri,
      );
    }
    return LspSymbol(
      name: _as<String>(m['name']) ?? '',
      kind: _int(m['kind'], 13),
      range: LspRange.fromJson(m['range']),
      selectionRange: LspRange.fromJson(m['selectionRange'] ?? m['range']),
      detail: _as<String>(m['detail']),
      children: [for (final c in _list(m['children'])) LspSymbol.fromJson(c)],
    );
  }

  final String name;
  final int kind;
  final LspRange range;
  final LspRange selectionRange;
  final String? detail;
  final String? container;

  /// For workspace symbols.
  final String? uri;
  final List<LspSymbol> children;

  String get kindName => symbolKindName(kind);
}

class LspSignatureHelp {
  const LspSignatureHelp(
    this.label,
    this.documentation,
    this.parameters,
    this.active,
  );

  /// The active signature, or `null` when there is none.
  static LspSignatureHelp? fromJson(Object? json) {
    final m = _map(json);
    final signatures = _list(m['signatures']);
    if (signatures.isEmpty) return null;
    final index = _int(m['activeSignature']).clamp(0, signatures.length - 1);
    final s = _map(signatures[index]);
    return LspSignatureHelp(
      _as<String>(s['label']) ?? '',
      markupText(s['documentation']),
      [
        for (final param in _list(s['parameters']))
          _as<String>(_map(param)['label']) ?? '',
      ],
      _int(s['activeParameter'] ?? m['activeParameter'], -1),
    );
  }

  final String label;
  final String? documentation;
  final List<String> parameters;
  final int active;
}

/// One node of the Flutter widget outline (`dart/textDocument/publishFlutterOutline`).
class FlutterOutline {
  const FlutterOutline({
    required this.kind,
    required this.range,
    required this.codeRange,
    this.label,
    this.className,
    this.variableName,
    this.dartElementName,
    this.children = const [],
  });

  factory FlutterOutline.fromJson(Object? json) {
    final m = _map(json);
    final element = _map(m['dartElement']);
    return FlutterOutline(
      kind: _as<String>(m['kind']) ?? '',
      range: LspRange.fromJson(m['range']),
      codeRange: LspRange.fromJson(m['codeRange'] ?? m['range']),
      label: _as<String>(m['label']),
      className: _as<String>(m['className']),
      variableName: _as<String>(m['variableName']),
      dartElementName: _as<String>(element['name']),
      children: [
        for (final c in _list(m['children'])) FlutterOutline.fromJson(c),
      ],
    );
  }

  final String kind;
  final LspRange range;
  final LspRange codeRange;
  final String? label;
  final String? className;
  final String? variableName;
  final String? dartElementName;
  final List<FlutterOutline> children;

  /// What the Structure view shows.
  String get title {
    if (className != null) {
      return variableName == null ? className! : '$className $variableName';
    }
    return dartElementName ?? label ?? kind;
  }

  bool get isWidget => kind == 'NEW_INSTANCE' || kind == 'INVOCATION';
}
