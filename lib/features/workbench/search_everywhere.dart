import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/lsp/lsp_types.dart';
import '../../src/workbench/actions.dart';
import '../../src/workbench/fuzzy.dart';
import '../editor/editor_model.dart';
import '../lsp/code_navigation.dart';
import 'project_session.dart';

enum SearchMode { all, files, symbols, actions, recent }

class _Item {
  const _Item({
    required this.title,
    this.subtitle,
    required this.icon,
    required this.run,
    this.trailing,
    this.disabled,
  });
  final String title;
  final String? subtitle;
  final IconData icon;
  final FutureOr<void> Function() run;
  final String? trailing;

  /// Why an action is disabled (shown, and running does nothing).
  final String? disabled;
}

/// Search Everywhere (Shift Shift), Find Action, Go to file, Go to symbol
/// and Recent files: one dialog with modes (spec 044 §3.3).
Future<void> showSearchEverywhere(
  BuildContext context, {
  required ProjectSession? session,
  SearchMode mode = SearchMode.all,
}) => showDialog<void>(
  context: context,
  barrierColor: Colors.black26,
  builder: (_) => _SearchDialog(session: session, mode: mode),
);

class _SearchDialog extends StatefulWidget {
  const _SearchDialog({required this.session, required this.mode});

  final ProjectSession? session;
  final SearchMode mode;

  @override
  State<_SearchDialog> createState() => _SearchDialogState();
}

class _SearchDialogState extends State<_SearchDialog> {
  late SearchMode _mode = widget.mode;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  List<_Item> _items = const [];
  int _index = 0;
  List<LspSymbol> _symbols = const [];
  Timer? _symbolTimer;
  int _symbolSeq = 0;
  String? _symbolsFor;

  ProjectSession? get session => widget.session;

  @override
  void initState() {
    super.initState();
    final doc = session?.editors.activeDocument;
    final selected = doc?.controller.selectedText ?? '';
    if (selected.isNotEmpty &&
        !selected.contains('\n') &&
        selected.length < 80) {
      _query.text = selected;
      _query.selection = TextSelection(
        baseOffset: 0,
        extentOffset: selected.length,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void dispose() {
    _symbolTimer?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _update() {
    final query = _query.text.trim();
    final ide = Services.of(context).ide;
    final s = session;
    final items = <_Item>[];
    final keymap = ide.keymap;

    if (_mode == SearchMode.recent && s != null) {
      for (final path in fuzzyRank(
        query,
        s.editors.recentFiles,
        (f) => p.relative(f, from: s.root),
        limit: 50,
      )) {
        items.add(_fileItem(s, path));
      }
    }
    if ((_mode == SearchMode.all || _mode == SearchMode.files) && s != null) {
      if (query.isEmpty && _mode == SearchMode.all) {
        for (final path in s.editors.recentFiles.take(8)) {
          items.add(_fileItem(s, path));
        }
      } else if (query.isNotEmpty) {
        final ranked = fuzzyRank(
          query,
          s.index.files,
          (f) => f,
          limit: _mode == SearchMode.files ? 60 : 12,
        );
        for (final rel in ranked) {
          items.add(_fileItem(s, p.join(s.root, rel)));
        }
      }
    }
    if ((_mode == SearchMode.all || _mode == SearchMode.symbols) && s != null) {
      for (final symbol in _symbols.take(
        _mode == SearchMode.symbols ? 60 : 10,
      )) {
        items.add(
          _Item(
            title: symbol.name,
            subtitle: [
              symbol.kindName,
              if (symbol.uri != null)
                p.relative(uriToPath(symbol.uri!) ?? '', from: s.root),
            ].join(' · '),
            icon: Icons.code,
            run: () {
              final path = symbol.uri == null ? null : uriToPath(symbol.uri!);
              if (path != null) {
                unawaited(
                  s.editors.openFile(
                    path,
                    line: symbol.range.start.line,
                    column: symbol.range.start.character,
                  ),
                );
              }
            },
          ),
        );
      }
      _scheduleSymbols(query);
    }
    if (_mode == SearchMode.all || _mode == SearchMode.actions) {
      final actions = ide.actions.all.where((a) => a.searchable);
      final ranked = query.isEmpty
          ? (_mode == SearchMode.actions
                ? actions.take(60).toList()
                : <IdeAction>[])
          : fuzzyRank(
              query,
              actions,
              (a) => '${a.title} ${a.keywords.join(' ')}',
              limit: _mode == SearchMode.actions ? 60 : 12,
            );
      for (final action in ranked) {
        items.add(
          _Item(
            title: action.title,
            subtitle: action.whyDisabled ?? action.category,
            icon: action.icon ?? Icons.bolt_outlined,
            trailing: keymap.labelOf(action.id),
            disabled: action.whyDisabled,
            run: action.run,
          ),
        );
      }
    }
    setState(() {
      _items = items;
      _index = 0;
    });
  }

  _Item _fileItem(ProjectSession s, String path) => _Item(
    title: p.basename(path),
    subtitle: p.relative(p.dirname(path), from: s.root),
    icon: iconForFile(path),
    run: () => unawaited(s.editors.openFile(path)),
  );

  void _scheduleSymbols(String query) {
    final s = session;
    if (s == null || query.length < 2) {
      _symbols = const [];
      _symbolsFor = null;
      return;
    }
    // Ask once per query: the results' own refresh must not ask again.
    if (query == _symbolsFor) return;
    _symbolsFor = query;
    _symbolTimer?.cancel();
    _symbolTimer = Timer(const Duration(milliseconds: 220), () async {
      final seq = ++_symbolSeq;
      final found = await searchSymbols(s, query);
      if (!mounted || seq != _symbolSeq || _query.text.trim() != query) return;
      _symbols = found;
      _symbolTimer = null;
      _update();
    });
  }

  void _activate(_Item item) {
    if (item.disabled != null) return;
    Navigator.of(context).pop();
    unawaited(Future<void>.microtask(item.run));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _move(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _move(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      final modes = SearchMode.values
          .where((m) => m != SearchMode.recent)
          .toList();
      final next =
          modes[(modes.indexOf(
                    _mode == SearchMode.recent ? SearchMode.all : _mode,
                  ) +
                  1) %
              modes.length];
      _mode = next;
      _update();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _move(int delta) {
    if (_items.isEmpty) return;
    setState(() => _index = (_index + delta).clamp(0, _items.length - 1));
    final offset = _index * 44.0;
    if (_scroll.hasClients) {
      final view = _scroll.position.viewportDimension;
      if (offset < _scroll.offset) {
        _scroll.jumpTo(offset);
      } else if (offset + 44 > _scroll.offset + view) {
        _scroll.jumpTo(offset + 44 - view);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final label = switch (_mode) {
      SearchMode.all => 'Search Everywhere',
      SearchMode.files => 'Files',
      SearchMode.symbols => 'Symbols',
      SearchMode.actions => 'Actions',
      SearchMode.recent => 'Recent files',
    };
    return Align(
      alignment: const Alignment(0, -0.6),
      child: Material(
        elevation: 16,
        color: c.surfaceElevated,
        borderRadius: BorderRadius.circular(XRadius.md),
        child: SizedBox(
          width: 720,
          height: 480,
          child: Focus(
            onKeyEvent: _onKey,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    XSpace.s3,
                    XSpace.s2,
                    XSpace.s3,
                    0,
                  ),
                  child: Row(
                    children: [
                      for (final mode in SearchMode.values)
                        if (mode != SearchMode.recent ||
                            _mode == SearchMode.recent)
                          Padding(
                            padding: const EdgeInsets.only(right: XSpace.s1),
                            child: ChoiceChip(
                              label: Text(switch (mode) {
                                SearchMode.all => 'All',
                                SearchMode.files => 'Files',
                                SearchMode.symbols => 'Symbols',
                                SearchMode.actions => 'Actions',
                                SearchMode.recent => 'Recent',
                              }),
                              selected: _mode == mode,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) {
                                _mode = mode;
                                _update();
                              },
                            ),
                          ),
                      const Spacer(),
                      Text(
                        'Tab: next mode',
                        style: XType.statusMeta.copyWith(color: c.textMuted),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(XSpace.s3),
                  child: TextField(
                    controller: _query,
                    autofocus: true,
                    style: XType.body.copyWith(
                      color: c.textPrimary,
                      fontSize: 15,
                    ),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: label,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (_) => _update(),
                    onSubmitted: (_) {
                      if (_items.isNotEmpty) _activate(_items[_index]);
                    },
                  ),
                ),
                Expanded(
                  child: _items.isEmpty
                      ? Center(
                          child: Text(
                            session == null && _mode != SearchMode.actions
                                ? 'Open a project to search its files.'
                                : (_query.text.isEmpty
                                      ? 'Type to search.'
                                      : 'Nothing found.'),
                            style: XType.support.copyWith(color: c.textMuted),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          itemExtent: 44,
                          itemCount: _items.length,
                          itemBuilder: (context, i) {
                            final item = _items[i];
                            final active = i == _index;
                            return InkWell(
                              onTap: () => _activate(item),
                              child: Container(
                                color: active ? c.selection : null,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: XSpace.s3,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      item.icon,
                                      size: 18,
                                      color: item.disabled != null
                                          ? c.textMuted
                                          : (active
                                                ? c.onSelection
                                                : c.textSecondary),
                                    ),
                                    const SizedBox(width: XSpace.s3),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.title,
                                            overflow: TextOverflow.ellipsis,
                                            style: XType.body.copyWith(
                                              color: item.disabled != null
                                                  ? c.textMuted
                                                  : (active
                                                        ? c.onSelection
                                                        : c.textPrimary),
                                            ),
                                          ),
                                          if (item.subtitle != null &&
                                              item.subtitle!.isNotEmpty)
                                            Text(
                                              item.subtitle!,
                                              overflow: TextOverflow.ellipsis,
                                              style: XType.statusMeta.copyWith(
                                                color: active
                                                    ? c.onSelection
                                                    : c.textMuted,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (item.trailing != null)
                                      Text(
                                        item.trailing!,
                                        style: XType.statusMeta.copyWith(
                                          color: active
                                              ? c.onSelection
                                              : c.textMuted,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
