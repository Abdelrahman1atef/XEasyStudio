import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/documents.dart';
import '../../src/workspace/text_search.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// Requests to the Find tool window (a folder to search, replace mode).
final Expando<ValueNotifier<({String folder, bool replace, String text})?>>
_requests = Expando();

ValueNotifier<({String folder, bool replace, String text})?> _requestOf(
  ProjectSession s,
) => _requests[s] ??= ValueNotifier(null);

/// Opens Find in Files, limited to [folder] (relative, `/`).
void openFindInPath(
  ProjectSession session,
  String folder, {
  bool replace = false,
  String text = '',
}) {
  _requestOf(session).value = (
    folder: folder == '.' ? '' : folder,
    replace: replace,
    text: text,
  );
  session.layout.open('find', ToolWindowSide.left);
}

/// The Find tool window (spec 044 §3.3): find and replace in files, and the
/// results of Find usages.
class FindView extends StatefulWidget {
  const FindView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<FindView> createState() => _FindViewState();
}

class _FindViewState extends State<FindView> {
  final _query = TextEditingController();
  final _replace = TextEditingController();
  final _mask = TextEditingController();
  final _queryFocus = FocusNode();
  bool _regex = false;
  bool _caseSensitive = false;
  bool _wholeWord = false;
  bool _replaceMode = false;
  String _folder = '';
  bool _searching = false;
  final Set<String> _collapsed = {};

  ProjectSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    _requestOf(session).addListener(_onRequest);
    session.findResults.addListener(_changed);
    _onRequest();
  }

  @override
  void dispose() {
    _requestOf(session).removeListener(_onRequest);
    session.findResults.removeListener(_changed);
    _query.dispose();
    _replace.dispose();
    _mask.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onRequest() {
    final request = _requestOf(session).value;
    if (request == null) return;
    _requestOf(session).value = null;
    setState(() {
      _folder = request.folder;
      _replaceMode = request.replace;
      if (request.text.isNotEmpty) _query.text = request.text;
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _queryFocus.requestFocus(),
    );
  }

  SearchQuery get _searchQuery => SearchQuery(
    _query.text,
    regex: _regex,
    caseSensitive: _caseSensitive,
    wholeWord: _wholeWord,
    fileMask: _mask.text,
    folder: _folder,
  );

  Future<void> _search() async {
    if (_query.text.isEmpty) return;
    setState(() => _searching = true);
    final query = _searchQuery;
    if (session.index.files.isEmpty) await session.index.scan();
    final result = await TextSearch.run(
      session.root,
      session.index.files,
      query,
      overrides: session.documents.unsavedTexts(),
    );
    if (!mounted) return;
    setState(() => _searching = false);
    final where = _folder.isEmpty ? 'project' : _folder;
    session.findResults.value = FindResults(
      '"${query.pattern}" in $where (${result.matches.length})',
      [
        for (final m in result.matches)
          FindHit(
            path: p.join(session.root, m.path),
            line: m.line,
            column: m.column,
            length: m.length,
            preview: m.lineText,
          ),
      ],
      note:
          result.error ??
          (result.truncated
              ? 'Showing the first ${TextSearch.maxMatches} matches.'
              : null),
    );
  }

  Future<void> _replaceAll() async {
    final results = session.findResults.value;
    if (results == null || results.hits.isEmpty || _query.text.isEmpty) return;
    final files = results.hits.map((h) => h.path).toSet();
    final ok = await showXConfirmDialog(
      context,
      title: 'Replace in ${files.length} file${files.length == 1 ? '' : 's'}?',
      message:
          'Replaces ${results.hits.length} match${results.hits.length == 1 ? '' : 'es'} of "${_query.text}" with "${_replace.text}". '
          'Open files can be undone in the editor; local history keeps saved files.',
      confirmLabel: 'Replace all',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final query = _searchQuery;
    var total = 0;
    for (final path in files) {
      try {
        final open = session.documents.find(path);
        if (open != null) {
          final (text, count) = TextSearch.replace(
            open.text,
            query,
            _replace.text,
          );
          if (count == 0) continue;
          final last = open.controller.lineCount - 1;
          open.applyEdits([
            TextRangeEdit(
              startLine: 0,
              startColumn: 0,
              endLine: last,
              endColumn: open.controller.codeLines[last].length,
              newText: text,
            ),
          ]);
          total += count;
        } else {
          final decoded = await session.files.read(path);
          final (text, count) = TextSearch.replace(
            decoded.text,
            query,
            _replace.text,
          );
          if (count == 0) continue;
          await session.history?.record(path, decoded.text);
          await session.files.write(
            path,
            text,
            encoding: decoded.encoding,
            lineEnding: decoded.lineEnding,
          );
          total += count;
        }
      } on Object catch (e) {
        if (mounted) {
          showIdeNotice(context, 'Could not change ${p.basename(path)}: $e');
        }
      }
    }
    if (!mounted) return;
    showIdeNotice(context, 'Replaced $total match${total == 1 ? '' : 'es'}.');
    await _search();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final results = session.findResults.value;
    InputDecoration field(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      border: const OutlineInputBorder(),
    );
    final byFile = <String, List<FindHit>>{};
    for (final hit in results?.hits ?? const <FindHit>[]) {
      (byFile[hit.path] ??= []).add(hit);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          title: 'Find',
          actions: [
            IdeIconButton(
              icon: _replaceMode
                  ? Icons.find_replace
                  : Icons.find_replace_outlined,
              tooltip: 'Replace in files',
              active: _replaceMode,
              onPressed: () => setState(() => _replaceMode = !_replaceMode),
            ),
            IdeIconButton(
              icon: Icons.clear_all,
              tooltip: 'Clear results',
              onPressed: results == null
                  ? null
                  : () => session.findResults.value = null,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.all(XSpace.s2),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _query,
                      focusNode: _queryFocus,
                      style: XType.mono.copyWith(color: c.textPrimary),
                      decoration: field('Text to find'),
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  IdeIconButton(
                    icon: Icons.text_fields,
                    tooltip: 'Match case',
                    active: _caseSensitive,
                    onPressed: () =>
                        setState(() => _caseSensitive = !_caseSensitive),
                  ),
                  IdeIconButton(
                    icon: Icons.abc,
                    tooltip: 'Whole words',
                    active: _wholeWord,
                    onPressed: () => setState(() => _wholeWord = !_wholeWord),
                  ),
                  IdeIconButton(
                    icon: Icons.data_array,
                    tooltip: 'Regular expression',
                    active: _regex,
                    onPressed: () => setState(() => _regex = !_regex),
                  ),
                ],
              ),
              if (_replaceMode) ...[
                const SizedBox(height: XSpace.s1),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _replace,
                        style: XType.mono.copyWith(color: c.textPrimary),
                        decoration: field(
                          _regex
                              ? r'Replace with ($1 for groups)'
                              : 'Replace with',
                        ),
                      ),
                    ),
                    const SizedBox(width: XSpace.s1),
                    TextButton(
                      onPressed: results == null || results.hits.isEmpty
                          ? null
                          : _replaceAll,
                      child: const Text('Replace all'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: XSpace.s1),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _mask,
                      style: XType.support.copyWith(color: c.textPrimary),
                      decoration: field('File mask: *.dart, *.yaml'),
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  const SizedBox(width: XSpace.s1),
                  if (_folder.isNotEmpty)
                    InputChip(
                      label: Text(_folder, overflow: TextOverflow.ellipsis),
                      onDeleted: () => setState(() => _folder = ''),
                      visualDensity: VisualDensity.compact,
                    ),
                  const SizedBox(width: XSpace.s1),
                  FilledButton(
                    onPressed: _searching ? null : _search,
                    child: _searching
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Find'),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (results != null)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: XSpace.s3,
              vertical: XSpace.s1,
            ),
            child: Text(
              [results.title, ?results.note].join(' · '),
              style: XType.statusMeta.copyWith(color: c.textSecondary),
            ),
          ),
        Expanded(
          child: results == null
              ? const PanelHint(
                  'Find text in the project, or use Find usages (Alt+F7) in the editor.',
                  icon: Icons.manage_search,
                )
              : results.hits.isEmpty
              ? const PanelHint('Nothing found.')
              : ListView(
                  children: [
                    for (final entry in byFile.entries) ...[
                      IdeRow(
                        onTap: () => setState(() {
                          if (!_collapsed.remove(entry.key)) {
                            _collapsed.add(entry.key);
                          }
                        }),
                        child: Row(
                          children: [
                            Icon(
                              _collapsed.contains(entry.key)
                                  ? Icons.chevron_right
                                  : Icons.expand_more,
                              size: 16,
                              color: c.textMuted,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                p.relative(entry.key, from: session.root),
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: XSpace.s2),
                            Text(
                              '${entry.value.length}',
                              style: XType.statusMeta.copyWith(
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!_collapsed.contains(entry.key))
                        for (final hit in entry.value)
                          IdeRow(
                            indent: 22,
                            onTap: () => session.editors.openFile(
                              hit.path,
                              line: hit.line,
                              column: hit.column,
                              length: hit.length,
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 44,
                                  child: Text(
                                    '${hit.line + 1}',
                                    style: XType.statusMeta.copyWith(
                                      color: c.textMuted,
                                    ),
                                  ),
                                ),
                                Expanded(child: _preview(c, hit)),
                              ],
                            ),
                          ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _preview(XColors c, FindHit hit) {
    final text = hit.preview;
    final style = XType.mono.copyWith(color: c.textPrimary, fontSize: 12);
    if (hit.length <= 0 ||
        hit.column < 0 ||
        hit.column + hit.length > text.length) {
      return Text(
        text.trim(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final start = text.length - text.trimLeft().length;
    final column = hit.column;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: text.substring(column > start ? start : column, column),
          ),
          TextSpan(
            text: text.substring(column, column + hit.length),
            style: TextStyle(
              backgroundColor: c.warning.withValues(alpha: 0.35),
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: text.substring(column + hit.length)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
