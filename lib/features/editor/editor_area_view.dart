import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/workbench/actions.dart';
import '../../src/workspace/documents.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'code_editor_view.dart';
import 'editor_model.dart';

/// Asks before closing a tab with unsaved changes.
Future<bool?> confirmCloseDocument(BuildContext context, Document doc) =>
    showSaveChangesDialog(context, doc.name);

/// The editor area (spec 044 §1, §3.1): tab groups, breadcrumbs, editors.
class EditorAreaView extends StatelessWidget {
  const EditorAreaView({super.key, required this.session});

  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final editors = session.editors;
    return ListenableBuilder(
      listenable: editors,
      builder: (context, _) {
        if (editors.groups.length == 1) {
          return _GroupView(session: session, index: 0);
        }
        final c = XTheme.of(context).colors;
        final horizontal = editors.splitAxis == Axis.horizontal;
        final children = <Widget>[
          Expanded(child: _GroupView(session: session, index: 0)),
          horizontal
              ? Container(width: 1, color: c.border)
              : Container(height: 1, color: c.border),
          Expanded(child: _GroupView(session: session, index: 1)),
        ];
        return horizontal
            ? Row(children: children)
            : Column(children: children);
      },
    );
  }
}

class _GroupView extends StatelessWidget {
  const _GroupView({required this.session, required this.index});

  final ProjectSession session;
  final int index;

  @override
  Widget build(BuildContext context) {
    final editors = session.editors;
    if (index >= editors.groups.length) return const SizedBox.shrink();
    final group = editors.groups[index];
    final c = XTheme.of(context).colors;
    return Listener(
      onPointerDown: (_) => editors.activateGroup(index),
      child: ListenableBuilder(
        listenable: group,
        builder: (context, _) {
          final active = group.active;
          final focused = editors.activeGroupIndex == index;
          return Container(
            color: c.editor,
            child: Column(
              children: [
                _TabBar(session: session, group: group, focused: focused),
                if (active is FileTab)
                  _Breadcrumbs(session: session, tab: active),
                Expanded(
                  child: active == null
                      ? _EmptyEditor(session: session)
                      : KeyedSubtree(
                          key: ValueKey(active.key),
                          child: _content(context, active, focused),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _content(BuildContext context, EditorTab tab, bool focused) {
    final c = XTheme.of(context).colors;
    switch (tab) {
      case ViewTab():
        return tab.builder(context);
      case FileTab():
        if (tab.isImage) return _ImageView(path: tab.path);
        if (tab.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        final document = tab.document;
        if (document == null) {
          return PanelHint(
            '${tab.error ?? 'This file could not be opened.'}',
            icon: Icons.insert_drive_file_outlined,
            action: OutlinedButton(
              onPressed: () =>
                  Services.of(context).launcher.openFolder(tab.path),
              child: const Text('Open in another app'),
            ),
          );
        }
        return ColoredBox(
          color: c.editor,
          child: CodeEditorView(
            session: session,
            tab: tab,
            document: document,
            active: focused,
          ),
        );
    }
  }
}

class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.session,
    required this.group,
    required this.focused,
  });

  final ProjectSession session;
  final EditorGroup group;
  final bool focused;

  Future<void> _close(BuildContext context, EditorTab tab) => session.editors
      .close(tab, confirm: (doc) => confirmCloseDocument(context, doc));

  Future<void> _menu(
    BuildContext context,
    EditorTab tab,
    Offset position,
  ) async {
    final keymap = Services.of(context).ide.keymap;
    final pinned = group.pinned.contains(tab.key);
    final choice = await showIdeMenu<String>(context, position, [
      ideMenuItem(
        'close',
        'Close',
        shortcut: keymap.labelOf(IdeActionIds.closeTab),
      ),
      ideMenuItem('others', 'Close other tabs'),
      ideMenuItem('all', 'Close all tabs'),
      const PopupMenuDivider(),
      ideMenuItem(
        'pin',
        pinned ? 'Unpin tab' : 'Pin tab',
        icon: Icons.push_pin_outlined,
      ),
      ideMenuItem('right', 'Split right', icon: Icons.vertical_split_outlined),
      ideMenuItem('down', 'Split down', icon: Icons.horizontal_split_outlined),
      if (session.editors.isSplit) ideMenuItem('unsplit', 'Unsplit'),
      if (tab is FileTab) ...[
        const PopupMenuDivider(),
        ideMenuItem('copy', 'Copy path', icon: Icons.link),
        ideMenuItem(
          'reveal',
          'Reveal in Explorer',
          icon: Icons.folder_open_outlined,
        ),
      ],
    ]);
    if (!context.mounted || choice == null) return;
    switch (choice) {
      case 'close':
        await _close(context, tab);
      case 'others':
        await session.editors.closeOthers(
          tab,
          confirm: (doc) => confirmCloseDocument(context, doc),
        );
      case 'all':
        await session.editors.closeAll(
          confirm: (doc) => confirmCloseDocument(context, doc),
        );
      case 'pin':
        group.togglePin(tab);
      case 'right':
        await session.editors.split(Axis.horizontal);
      case 'down':
        await session.editors.split(Axis.vertical);
      case 'unsplit':
        session.editors.unsplit();
      case 'copy':
        copyWithNotice(context, (tab as FileTab).path, 'Path copied');
      case 'reveal':
        await Services.of(context).launcher
            .openFolder(p.dirname((tab as FileTab).path));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: c.toolbar,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (var i = 0; i < group.tabs.length; i++)
            _tab(context, c, group.tabs[i], i == group.activeIndex),
        ],
      ),
    );
  }

  Widget _tab(BuildContext context, XColors c, EditorTab tab, bool active) {
    final pinned = group.pinned.contains(tab.key);
    final git = tab is FileTab ? session.git.statusOf(tab.path) : null;
    final color = git == null
        ? (active ? c.textPrimary : c.textSecondary)
        : (git.untracked
              ? c.warning
              : (git.state.name == 'added' ? c.success : c.info));
    return GestureDetector(
      onTertiaryTapUp: (_) => _close(context, tab),
      onSecondaryTapUp: (d) => _menu(context, tab, d.globalPosition),
      child: InkWell(
        onTap: () {
          group.activate(group.tabs.indexOf(tab));
          session.editors.focusRequest.value++;
        },
        child: Tooltip(
          message: tab.tooltip ?? tab.title,
          waitDuration: const Duration(milliseconds: 700),
          child: Container(
            padding: const EdgeInsets.only(left: XSpace.s3, right: XSpace.s1),
            decoration: BoxDecoration(
              color: active ? c.editor : null,
              border: Border(
                bottom: BorderSide(
                  color: active && focused ? c.primary : Colors.transparent,
                  width: 2,
                ),
                right: BorderSide(color: c.border),
              ),
            ),
            child: Row(
              children: [
                if (pinned)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(Icons.push_pin, size: 12, color: c.textMuted),
                  ),
                Icon(tab.icon, size: 14, color: c.textMuted),
                const SizedBox(width: 6),
                Text(
                  tab.title,
                  style: XType.toolbar.copyWith(
                    color: color,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 20,
                  child: tab.dirty
                      ? Tooltip(
                          message: 'Unsaved changes',
                          child: Icon(
                            Icons.circle,
                            size: 8,
                            color: c.textSecondary,
                          ),
                        )
                      : InkWell(
                          onTap: () => _close(context, tab),
                          child: Icon(
                            Icons.close,
                            size: 14,
                            color: c.textMuted,
                          ),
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

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({required this.session, required this.tab});

  final ProjectSession session;
  final FileTab tab;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final relative = session.files.contains(tab.path)
        ? p.relative(tab.path, from: session.root)
        : tab.path;
    final parts = p.split(relative);
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: c.border.withValues(alpha: 0.5)),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < parts.length; i++) ...[
              if (i > 0)
                Icon(Icons.chevron_right, size: 13, color: c.textMuted),
              Text(
                parts[i],
                style: XType.statusMeta.copyWith(
                  color: i == parts.length - 1 ? c.textPrimary : c.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmptyEditor extends StatelessWidget {
  const _EmptyEditor({required this.session});

  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final keymap = Services.of(context).ide.keymap;
    Widget hint(String text, String id) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 160,
            child: Text(
              text,
              textAlign: TextAlign.right,
              style: XType.body.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(width: XSpace.s3),
          SizedBox(
            width: 140,
            child: Text(
              keymap.labelOf(id) ?? '',
              style: XType.body.copyWith(color: c.primary),
            ),
          ),
        ],
      ),
    );
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          hint('Search Everywhere', IdeActionIds.searchEverywhere),
          hint('Go to file', IdeActionIds.goToFile),
          hint('Recent files', IdeActionIds.recentFiles),
          hint('Find action', IdeActionIds.findAction),
          hint('Project view', IdeActionIds.toolWindow('project')),
          hint('Terminal', IdeActionIds.toolWindow('terminal')),
          const SizedBox(height: XSpace.s4),
          Text(
            'Drop a file name into Go to file, or double-click a file in the Project view.',
            style: XType.support.copyWith(color: c.textMuted),
          ),
        ],
      ),
    );
  }
}

class _ImageView extends StatelessWidget {
  const _ImageView({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final file = File(path);
    final size = file.existsSync() ? file.lengthSync() : 0;
    return Column(
      children: [
        Expanded(
          child: InteractiveViewer(
            maxScale: 16,
            child: Center(
              child: Image.file(
                file,
                filterQuality: FilterQuality.medium,
                errorBuilder: (context, error, stack) =>
                    PanelHint('This image cannot be shown: $error'),
              ),
            ),
          ),
        ),
        Container(
          height: 24,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
          child: Text(
            '${p.basename(path)} · ${(size / 1024).toStringAsFixed(1)} KB · scroll or pinch to zoom',
            style: XType.statusMeta.copyWith(color: c.textMuted),
          ),
        ),
      ],
    );
  }
}

/// Saves every dirty document, then runs [then].
Future<void> saveAllThen(
  ProjectSession session,
  FutureOr<void> Function() then,
) async {
  await session.documents.saveAll();
  await then();
}
