import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/vcs/git_models.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/project_files.dart';
import '../editor/editor_model.dart';
import '../run/run_actions.dart';
import '../vcs/vcs_actions.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'find_view.dart';

/// The Project tool window (spec 044 §3.1): the folder tree with git
/// colours, excluded folders dimmed, and file actions.
class ProjectTreeView extends StatefulWidget {
  const ProjectTreeView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<ProjectTreeView> createState() => _ProjectTreeViewState();
}

class _Row {
  const _Row(this.entry, this.depth);
  final FileEntry entry;
  final int depth;
}

class _ProjectTreeViewState extends State<ProjectTreeView> {
  final Map<String, List<FileEntry>> _children = {};
  final Set<String> _expanded = {};
  String? _selected;
  final _focus = FocusNode(debugLabel: 'project tree');
  final _scroll = ScrollController();
  List<_Row> _rows = const [];

  ProjectSession get session => widget.session;

  String _key(String path) => FileTab.keyOf(path);

  @override
  void initState() {
    super.initState();
    _expanded.add(_key(session.root));
    session.treeVersion.addListener(_reloadAll);
    session.git.addListener(_onGit);
    unawaited(_reloadAll());
  }

  @override
  void dispose() {
    session.treeVersion.removeListener(_reloadAll);
    session.git.removeListener(_onGit);
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onGit() {
    if (mounted) setState(() {});
  }

  Future<void> _reloadAll() async {
    final dirs = [
      session.root,
      ..._children.keys.where((k) => _expanded.contains(k)),
    ];
    for (final dir in dirs.toSet()) {
      await _load(dir);
    }
    _rebuildRows();
  }

  Future<void> _load(String dir) async {
    try {
      _children[_key(dir)] = await session.files.list(dir);
    } on Object {
      _children.remove(_key(dir));
    }
  }

  void _rebuildRows() {
    final rows = <_Row>[];
    void walk(String dir, int depth) {
      for (final entry in _children[_key(dir)] ?? const <FileEntry>[]) {
        rows.add(_Row(entry, depth));
        if (entry.isDirectory && _expanded.contains(_key(entry.path))) {
          walk(entry.path, depth + 1);
        }
      }
    }

    walk(session.root, 0);
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _toggle(FileEntry entry) async {
    final key = _key(entry.path);
    if (_expanded.remove(key)) {
      _rebuildRows();
      return;
    }
    _expanded.add(key);
    if (!_children.containsKey(key)) await _load(entry.path);
    _rebuildRows();
  }

  void _open(FileEntry entry) {
    if (entry.isDirectory) {
      unawaited(_toggle(entry));
    } else {
      unawaited(session.editors.openFile(entry.path));
    }
  }

  /// Expands the folders down to [path] and selects it.
  Future<void> reveal(String path) async {
    var dir = p.dirname(path);
    final chain = <String>[];
    while (session.files.contains(dir) && _key(dir) != _key(session.root)) {
      chain.insert(0, dir);
      dir = p.dirname(dir);
    }
    for (final d in chain) {
      _expanded.add(_key(d));
      if (!_children.containsKey(_key(d))) await _load(d);
    }
    _selected = _key(path);
    _rebuildRows();
    final index = _rows.indexWhere((r) => _key(r.entry.path) == _selected);
    if (index >= 0 && _scroll.hasClients) {
      _scroll.jumpTo(
        (index * 24.0 - 120).clamp(0, _scroll.position.maxScrollExtent),
      );
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final index = _rows.indexWhere((r) => _key(r.entry.path) == _selected);
    void select(int i) {
      if (i < 0 || i >= _rows.length) return;
      setState(() => _selected = _key(_rows[i].entry.path));
    }

    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        select(index + 1);
      case LogicalKeyboardKey.arrowUp:
        select(index - 1);
      case LogicalKeyboardKey.arrowRight:
        if (index >= 0 &&
            _rows[index].entry.isDirectory &&
            !_expanded.contains(_selected)) {
          unawaited(_toggle(_rows[index].entry));
        }
      case LogicalKeyboardKey.arrowLeft:
        if (index >= 0 &&
            _rows[index].entry.isDirectory &&
            _expanded.contains(_selected)) {
          unawaited(_toggle(_rows[index].entry));
        }
      case LogicalKeyboardKey.enter:
        if (index >= 0) _open(_rows[index].entry);
      case LogicalKeyboardKey.delete:
        if (index >= 0) unawaited(_delete(_rows[index].entry));
      case LogicalKeyboardKey.f2:
        if (index >= 0) unawaited(_rename(_rows[index].entry));
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _newEntry(String dir, {required bool folder}) async {
    final name = await showTextPrompt(
      context,
      title: folder ? 'New folder' : 'New file',
      label: 'Name',
      hint: folder ? 'assets/images' : 'lib/src/widget.dart',
      okLabel: 'Create',
      validate: (v) => v.trim().isEmpty ? 'Enter a name.' : null,
    );
    if (name == null || !mounted) return;
    try {
      final path = folder
          ? await session.files.createDirectory(dir, name)
          : await session.files.createFile(dir, name);
      await _load(dir);
      session.index.scheduleRefresh();
      if (!folder) {
        await reveal(path);
        await session.editors.openFile(path);
      } else {
        await reveal(path);
      }
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, '$e');
    }
  }

  Future<void> _rename(FileEntry entry) async {
    final name = await showTextPrompt(
      context,
      title: 'Rename',
      label: 'New name',
      initial: entry.name,
      okLabel: 'Rename',
      selectBaseName: !entry.isDirectory,
      validate: (v) => v.trim().isEmpty ? 'Enter a name.' : null,
    );
    if (name == null || name == entry.name || !mounted) return;
    try {
      final to = await session.files.rename(entry.path, name);
      session.editors.fileMoved(entry.path, to);
      await _load(p.dirname(entry.path));
      session.index.scheduleRefresh();
      await reveal(to);
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, 'Could not rename: $e');
    }
  }

  Future<void> _delete(FileEntry entry) async {
    final ok = await showXConfirmDialog(
      context,
      title: 'Delete ${entry.name}?',
      message: Platform.isWindows
          ? '${entry.isDirectory ? 'This folder and everything in it goes' : 'It goes'} to the Recycle Bin.'
          : 'This cannot be undone.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      final result = await session.files.delete(entry.path);
      await session.editors.fileDeleted(entry.path);
      await _load(p.dirname(entry.path));
      session.index.scheduleRefresh();
      _rebuildRows();
      if (mounted && !result.recycled && Platform.isWindows) {
        showIdeNotice(
          context,
          'The Recycle Bin was not available, so ${entry.name} was deleted for good.',
        );
      }
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, 'Could not delete: $e');
    }
  }

  Future<void> _menu(FileEntry? entry, Offset position) async {
    final dir = entry == null
        ? session.root
        : (entry.isDirectory ? entry.path : p.dirname(entry.path));
    final git = session.git;
    final status = entry == null ? null : git.statusOf(entry.path);
    final isTest =
        entry != null &&
        (entry.name.endsWith('_test.dart') ||
            (entry.isDirectory && entry.name == 'test'));
    final choice = await showIdeMenu<String>(context, position, [
      ideMenuItem('newFile', 'New file…', icon: Icons.note_add_outlined),
      ideMenuItem(
        'newFolder',
        'New folder…',
        icon: Icons.create_new_folder_outlined,
      ),
      if (entry != null) ...[
        const PopupMenuDivider(),
        ideMenuItem(
          'rename',
          'Rename…',
          icon: Icons.drive_file_rename_outline,
          shortcut: 'F2',
        ),
        ideMenuItem(
          'delete',
          'Delete…',
          icon: Icons.delete_outline,
          shortcut: 'Delete',
          destructive: true,
        ),
        ideMenuItem('copyPath', 'Copy path', icon: Icons.link),
        ideMenuItem('copyRelative', 'Copy relative path', icon: Icons.link),
      ],
      const PopupMenuDivider(),
      ideMenuItem(
        'reveal',
        'Reveal in Explorer',
        icon: Icons.folder_open_outlined,
      ),
      ideMenuItem(
        'terminal',
        'Open in terminal',
        icon: Icons.terminal,
        enabled: session.trusted,
      ),
      ideMenuItem('findHere', 'Find in folder…', icon: Icons.manage_search),
      if (isTest)
        ideMenuItem(
          'test',
          'Run tests',
          icon: Icons.play_arrow,
          enabled: session.trusted,
        ),
      if (git.isRepo && entry != null) ...[
        const PopupMenuDivider(),
        if (status != null && (status.unstaged || status.untracked))
          ideMenuItem('gitAdd', 'Git: add', icon: Icons.add),
        if (status != null && !entry.isDirectory && !status.untracked)
          ideMenuItem(
            'gitDiff',
            'Git: show diff',
            icon: Icons.difference_outlined,
          ),
        if (status != null)
          ideMenuItem(
            'gitRollback',
            'Git: rollback…',
            icon: Icons.undo,
            destructive: true,
          ),
        if (!entry.isDirectory)
          ideMenuItem('gitHistory', 'Git: show history', icon: Icons.history),
        if (status != null && status.untracked)
          ideMenuItem(
            'gitIgnore',
            'Git: add to .gitignore',
            icon: Icons.visibility_off_outlined,
          ),
      ],
    ]);
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'newFile':
        await _newEntry(dir, folder: false);
      case 'newFolder':
        await _newEntry(dir, folder: true);
      case 'rename':
        await _rename(entry!);
      case 'delete':
        await _delete(entry!);
      case 'copyPath':
        copyWithNotice(context, entry!.path, 'Path copied');
      case 'copyRelative':
        copyWithNotice(
          context,
          session.files.relative(entry!.path),
          'Relative path copied',
        );
      case 'reveal':
        await Services.of(context).launcher.openFolder(
          entry == null || entry.isDirectory ? dir : p.dirname(entry.path),
        );
      case 'terminal':
        session.terminals.open(directory: dir);
        session.layout.open('terminal', ToolWindowSide.bottom);
      case 'findHere':
        openFindInPath(session, session.files.relative(dir));
      case 'test':
        await runTests(
          context,
          session,
          path: entry!.isDirectory ? entry.path : entry.path,
        );
      case 'gitAdd':
        await git.stage([entry!.path]);
      case 'gitDiff':
        await showGitDiff(context, session, entry!.path);
      case 'gitRollback':
        await rollbackFiles(context, session, [entry!.path]);
      case 'gitHistory':
        openGitLogForFile(session, entry!.path);
      case 'gitIgnore':
        await git.addToGitignore(git.relative(entry!.path));
    }
  }

  Color _gitColor(XColors c, GitFileState? state) => switch (state) {
    GitFileState.modified || GitFileState.renamed => c.info,
    GitFileState.added => c.success,
    GitFileState.untracked => c.warning,
    GitFileState.conflicted || GitFileState.deleted => c.error,
    GitFileState.ignored => c.textMuted,
    null => c.textPrimary,
  };

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final git = session.git;
    return Column(
      children: [
        PanelHeader(
          title: 'Project',
          actions: [
            IdeIconButton(
              icon: Icons.my_location,
              tooltip: 'Select the open file',
              onPressed: session.editors.activeFileTab == null
                  ? null
                  : () => reveal(session.editors.activeFileTab!.path),
            ),
            IdeIconButton(
              icon: Icons.unfold_less,
              tooltip: 'Collapse all',
              onPressed: () {
                _expanded
                  ..clear()
                  ..add(_key(session.root));
                _rebuildRows();
              },
            ),
            IdeIconButton(
              icon: Icons.refresh,
              tooltip: 'Reload from disk',
              onPressed: _reloadAll,
            ),
          ],
        ),
        Expanded(
          child: GestureDetector(
            onSecondaryTapUp: (d) => _menu(null, d.globalPosition),
            child: Focus(
              focusNode: _focus,
              onKeyEvent: _onKey,
              child: _rows.isEmpty
                  ? const PanelHint('This folder is empty.')
                  : ListView.builder(
                      controller: _scroll,
                      itemCount: _rows.length,
                      itemExtent: 24,
                      itemBuilder: (context, i) {
                        final row = _rows[i];
                        final entry = row.entry;
                        final key = _key(entry.path);
                        final expanded = _expanded.contains(key);
                        final state = entry.isDirectory
                            ? (git.folderHasChanges(entry.path)
                                  ? GitFileState.modified
                                  : null)
                            : git.statusOf(entry.path)?.state;
                        final color = entry.excluded
                            ? c.textMuted
                            : _gitColor(c, state);
                        return IdeRow(
                          selected: _selected == key,
                          indent: row.depth * 14.0,
                          onTap: () {
                            _focus.requestFocus();
                            setState(() => _selected = key);
                            if (entry.isDirectory) unawaited(_toggle(entry));
                          },
                          onDoubleTap: entry.isDirectory
                              ? null
                              : () => _open(entry),
                          onSecondaryTap: (position) {
                            setState(() => _selected = key);
                            unawaited(_menu(entry, position));
                          },
                          child: Row(
                            children: [
                              SizedBox(
                                width: 16,
                                child: entry.isDirectory
                                    ? Icon(
                                        expanded
                                            ? Icons.expand_more
                                            : Icons.chevron_right,
                                        size: 16,
                                        color: c.textMuted,
                                      )
                                    : null,
                              ),
                              Icon(
                                entry.isDirectory
                                    ? (expanded
                                          ? Icons.folder_open
                                          : Icons.folder)
                                    : iconForFile(entry.path),
                                size: 15,
                                color: entry.isDirectory
                                    ? c.textSecondary
                                    : c.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  entry.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: _selected == key ? null : color,
                                    fontStyle: entry.excluded
                                        ? FontStyle.italic
                                        : null,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
