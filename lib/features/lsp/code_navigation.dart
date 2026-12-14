import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../src/lsp/lsp_types.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/text_codec.dart';
import '../editor/editor_ops.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Code navigation and refactoring through the Dart analysis server
/// (spec 044 Â§3.2). Each function explains what went wrong in a notice.

bool _ready(BuildContext context, ProjectSession session) {
  if (!session.trusted) {
    showIdeNotice(context, ProjectSession.safeModeReason);
    return false;
  }
  if (!session.language.ready) {
    showIdeNotice(
      context,
      session.language.problem ?? 'The Dart analysis server is startingâ€¦',
    );
    return false;
  }
  return true;
}

/// Opens [location] in the editor.
Future<void> openLocation(ProjectSession session, LspLocation location) async {
  final path = location.path;
  if (path == null) return;
  await session.editors.openFile(
    path,
    line: location.range.start.line,
    column: location.range.start.character,
  );
}

/// Go to definition (Ctrl+B / Ctrl+click).
Future<void> goToDefinition(
  BuildContext context,
  ProjectSession session,
) async {
  final doc = session.editors.activeDocument;
  if (doc == null || !_ready(context, session)) return;
  final caret = doc.caret;
  try {
    final locations = await session.language.definition(
      doc.path,
      caret.line,
      caret.column,
    );
    if (locations.isEmpty) {
      if (context.mounted) {
        showIdeNotice(context, 'Cannot find a declaration to go to.');
      }
      return;
    }
    if (locations.length == 1) {
      await openLocation(session, locations.single);
      return;
    }
    if (context.mounted) {
      await _showLocations(context, session, 'Declarations', locations);
    }
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, '$e');
  }
}
Future<void> findUsages(BuildContext context, ProjectSession session) async {
  final doc = session.editors.activeDocument;
  if (doc == null || !_ready(context, session)) return;
  final caret = doc.caret;
  final word = wordAtCaret(doc)?.word ?? 'symbol';
  try {
    final locations = await session.language.references(
      doc.path,
      caret.line,
      caret.column,
    );
    session.findResults.value = FindResults(
      'Usages of $word (${locations.length})',
      [
        for (final l in locations)
          if (l.path != null) _hit(session, l),
      ],
    );
    session.layout.open('find', ToolWindowSide.left);
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, '$e');
  }
}

FindHit _hit(ProjectSession session, LspLocation location) {
  final path = location.path!;
  var preview = '';
  final open = session.documents.find(path);
  try {
    final lines = open != null
        ? open.text.split('\n')
        : TextCodec.decode(File(path).readAsBytesSync()).text.split('\n');
    if (location.range.start.line < lines.length) {
      preview = lines[location.range.start.line].trim();
    }
  } on Object {
    // A file that cannot be read shows without a preview.
  }
  return FindHit(
    path: path,
    line: location.range.start.line,
    column: location.range.start.character,
    length: location.range.end.line == location.range.start.line
        ? location.range.end.character - location.range.start.character
        : 0,
    preview: preview,
  );
}

Future<void> _showLocations(
  BuildContext context,
  ProjectSession session,
  String title,
  List<LspLocation> locations,
) async {
  final chosen = await showDialog<LspLocation>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: [
        for (final l in locations)
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(l),
            child: Text(
              '${p.relative(l.path ?? l.uri, from: session.root)}:${l.range.start.line + 1}',
            ),
          ),
      ],
    ),
  );
  if (chosen != null) await openLocation(session, chosen);
}
Future<void> renameSymbol(BuildContext context, ProjectSession session) async {
  final doc = session.editors.activeDocument;
  if (doc == null || !_ready(context, session)) return;
  final caret = doc.caret;
  try {
    final prepared = await session.language.prepareRename(
      doc.path,
      caret.line,
      caret.column,
    );
    if (prepared == null) {
      if (context.mounted) showIdeNotice(context, 'This cannot be renamed.');
      return;
    }
    final current = prepared.placeholder.isNotEmpty
        ? prepared.placeholder
        : (wordAtCaret(doc)?.word ?? '');
    if (!context.mounted) return;
    final name = await showTextPrompt(
      context,
      title: 'Rename',
      label: 'New name for $current',
      initial: current,
      okLabel: 'Rename',
      validate: (v) => RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(v.trim())
          ? null
          : 'Use letters, digits, _ or \$, not starting with a digit.',
    );
    if (name == null || name.trim() == current) return;
    final edit = await session.language.rename(
      doc.path,
      caret.line,
      caret.column,
      name.trim(),
    );
    if (edit == null || edit.isEmpty) {
      if (context.mounted) showIdeNotice(context, 'Nothing to rename.');
      return;
    }
    final ok = await session.applyWorkspaceEdit(edit);
    if (context.mounted) {
      showIdeNotice(
        context,
        ok
            ? 'Renamed $current to ${name.trim()} in ${edit.fileCount} file${edit.fileCount == 1 ? '' : 's'}.'
            : 'The rename could not be applied to every file.',
      );
    }
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, '$e');
  }
}

/// Reformat code (Ctrl+Alt+L).
Future<void> formatDocument(
  BuildContext context,
  ProjectSession session,
) async {
  final doc = session.editors.activeDocument;
  if (doc == null || doc.language != 'dart' || !_ready(context, session)) {
    return;
  }
  try {
    final edits = await session.language.formatting(doc.path);
    doc.applyEdits([for (final e in edits) ProjectSession.toRangeEdit(e)]);
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, 'Could not format: $e');
  }
}

/// Optimize imports (Ctrl+Alt+O).
Future<void> organizeImports(
  BuildContext context,
  ProjectSession session,
) async {
  final doc = session.editors.activeDocument;
  if (doc == null || doc.language != 'dart' || !_ready(context, session)) {
    return;
  }
  try {
    final actions = await session.language.codeActions(
      doc.path,
      const LspRange(LspPosition(0, 0), LspPosition(0, 0)),
      only: const ['source.organizeImports'],
    );
    final action = actions.firstOrNull;
    if (action == null) return;
    await runCodeAction(session, action);
  } on Object catch (e) {
    if (context.mounted) showIdeNotice(context, '$e');
  }
}

/// Applies a code action: its edit, then its command.
Future<void> runCodeAction(ProjectSession session, LspCodeAction action) async {
  final edit = action.edit;
  if (edit != null) await session.applyWorkspaceEdit(edit);
  final command = action.command;
  if (command != null) await session.language.executeCommand(command);
}

/// Workspace symbols for Search Everywhere.
Future<List<LspSymbol>> searchSymbols(
  ProjectSession session,
  String query,
) async {
  if (!session.language.ready || query.trim().length < 2) return const [];
  try {
    return await session.language.workspaceSymbols(query.trim());
  } on Object {
    return const [];
  }
}
