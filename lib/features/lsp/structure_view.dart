import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/lsp/lsp_types.dart';
import '../../src/workspace/documents.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// The Structure tool window (spec 044 §3.2): the Flutter widget tree of
/// the open Dart file (from the analysis server's outline), or its symbols.
class StructureView extends StatefulWidget {
  const StructureView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<StructureView> createState() => _StructureViewState();
}

class _StructureViewState extends State<StructureView> {
  bool _widgets = true;
  List<LspSymbol> _symbols = const [];
  String? _symbolsFor;
  int _symbolsVersion = -1;
  StreamSubscription<DocumentEvent>? _events;

  ProjectSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    _events = session.documents.events.listen((e) {
      if (e.kind == DocumentEventKind.saved && !_widgets) {
        unawaited(_loadSymbols(force: true));
      }
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  Future<void> _loadSymbols({bool force = false}) async {
    final doc = session.editors.activeDocument;
    if (doc == null || doc.language != 'dart' || !session.language.ready) {
      return;
    }
    if (!force && _symbolsFor == doc.path && _symbolsVersion == doc.version) {
      return;
    }
    _symbolsFor = doc.path;
    _symbolsVersion = doc.version;
    try {
      final symbols = await session.language.documentSymbols(doc.path);
      if (mounted) setState(() => _symbols = symbols);
    } on Object {
      // Keep the previous list.
    }
  }

  void _reveal(Document doc, LspRange range) {
    unawaited(
      session.editors.openFile(
        doc.path,
        line: range.start.line,
        column: range.start.character,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([session.language, session.editors]),
      builder: (context, _) {
        final doc = session.editors.activeDocument;
        if (!_widgets) unawaited(_loadSymbols());
        final outline = doc == null
            ? null
            : session.language.outlineOf(doc.path);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PanelHeader(
              title: 'Structure',
              actions: [
                IdeIconButton(
                  icon: Icons.widgets_outlined,
                  tooltip: 'Flutter widgets',
                  active: _widgets,
                  onPressed: () => setState(() => _widgets = true),
                ),
                IdeIconButton(
                  icon: Icons.account_tree_outlined,
                  tooltip: 'Symbols',
                  active: !_widgets,
                  onPressed: () {
                    setState(() => _widgets = false);
                    unawaited(_loadSymbols(force: true));
                  },
                ),
              ],
            ),
            Expanded(
              child: doc == null || doc.language != 'dart'
                  ? const PanelHint('Open a Dart file to see its structure.')
                  : !session.trusted
                  ? const PanelHint(
                      ProjectSession.safeModeReason,
                      icon: Icons.shield_outlined,
                    )
                  : _widgets
                  ? (outline == null
                        ? const PanelHint(
                            'The widget outline appears once the file is analysed.',
                          )
                        : ListView(
                            children: [
                              for (final child in outline.children)
                                ..._outlineRows(c, doc, child, 0),
                            ],
                          ))
                  : ListView(
                      children: [
                        for (final s in _symbols) ..._symbolRows(c, doc, s, 0),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  Iterable<Widget> _outlineRows(
    XColors c,
    Document doc,
    FlutterOutline node,
    int depth,
  ) sync* {
    yield IdeRow(
      indent: depth * 14.0,
      onTap: () => _reveal(doc, node.range),
      child: Row(
        children: [
          Icon(
            node.isWidget ? Icons.widgets_outlined : Icons.data_object,
            size: 14,
            color: node.isWidget ? c.info : c.textMuted,
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(node.title, overflow: TextOverflow.ellipsis)),
          Text(
            ':${node.range.start.line + 1}',
            style: XType.statusMeta.copyWith(color: c.textMuted),
          ),
        ],
      ),
    );
    for (final child in node.children) {
      yield* _outlineRows(c, doc, child, depth + 1);
    }
  }

  Iterable<Widget> _symbolRows(
    XColors c,
    Document doc,
    LspSymbol symbol,
    int depth,
  ) sync* {
    yield IdeRow(
      indent: depth * 14.0,
      onTap: () => _reveal(doc, symbol.selectionRange),
      child: Row(
        children: [
          Icon(
            switch (symbol.kindName) {
              'class' || 'struct' || 'interface' => Icons.class_outlined,
              'method' || 'function' || 'constructor' => Icons.functions,
              'field' ||
              'property' ||
              'variable' ||
              'constant' => Icons.data_object,
              'enum' || 'enumMember' => Icons.list_alt,
              _ => Icons.label_outline,
            },
            size: 14,
            color: c.textMuted,
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(symbol.name, overflow: TextOverflow.ellipsis)),
          if (symbol.detail != null)
            Flexible(
              child: Text(
                symbol.detail!,
                overflow: TextOverflow.ellipsis,
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
            ),
        ],
      ),
    );
    for (final child in symbol.children) {
      yield* _symbolRows(c, doc, child, depth + 1);
    }
  }
}
