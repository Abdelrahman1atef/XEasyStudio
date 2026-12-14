import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/vcs/git_models.dart';
import '../../src/vcs/secret_files.dart';
import '../editor/editor_model.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'merge_view.dart';
import 'vcs_actions.dart';

/// The Commit tool window (spec 044 §3.7): changed files with check boxes,
/// a diff on double-click, the message with recent messages, amend, Commit
/// and Commit and Push. Conflicts and a merge in progress show on top.
class CommitView extends StatefulWidget {
  const CommitView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<CommitView> createState() => _CommitViewState();
}

class _CommitViewState extends State<CommitView> {
  final _message = TextEditingController();
  final Set<String> _unchecked = {};
  bool _amend = false;
  String? _selected;

  /// Group changes by folder (Android Studio's "Group By: Directory").
  bool _byFolder = true;
  final Set<String> _collapsedGroups = {};

  ProjectSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.git.addListener(_changed);
  }

  @override
  void dispose() {
    session.git.removeListener(_changed);
    _message.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<GitFileStatus> get _changes => session.git.status.changes;

  GitFileStatus? get _selectedStatus =>
      _changes.where((f) => f.path == _selected).firstOrNull;

  List<String> get _checkedPaths => [
    for (final f in _changes)
      if (!f.conflict && !_unchecked.contains(f.path))
        session.git.absolute(f.path),
  ];

  Future<void> _commit({required bool push}) async {
    final git = session.git;
    final message = _message.text.trim();
    if (message.isEmpty) {
      showIdeNotice(context, 'Write a commit message first.');
      return;
    }
    final paths = _checkedPaths;
    if (paths.isEmpty && !_amend) {
      showIdeNotice(context, 'Select the files to commit.');
      return;
    }
    if (!session.trusted) {
      showIdeNotice(context, ProjectSession.safeModeReason);
      return;
    }
    // spec 044 §3.7: warn before a signing secret is committed.
    final secrets = git.secretsAmong(paths);
    if (secrets.isNotEmpty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.key_off_outlined),
          title: const Text('These files look like secrets'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final s in secrets)
                  Text(
                    '• ${p.relative(s.path, from: session.root)}: ${s.reason}',
                  ),
                const SizedBox(height: XSpace.s3),
                const Text(
                  'Anyone with access to the repository could use them. Usually they belong in .gitignore.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop('commit'),
              child: const Text('Commit anyway'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop('ignore'),
              child: const Text('Ignore them and commit the rest'),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      if (choice == 'ignore') {
        for (final s in secrets) {
          await git.addToGitignore(ignorePatternFor(git.relative(s.path)));
          paths.remove(s.path);
        }
        if (paths.isEmpty && !_amend) return;
      }
    }
    await session.documents.saveAll();
    final outcome = await git.commit(
      message,
      absolutePaths: paths,
      amend: _amend,
    );
    if (!mounted) return;
    if (!outcome.ok) {
      await showGitError(context, outcome.message);
      return;
    }
    session.ide.settings.rememberCommitMessage(message);
    _message.clear();
    _unchecked.clear();
    setState(() => _amend = false);
    showIdeNotice(context, 'Committed.');
    if (push) await pushDialog(context, session);
  }

  Future<void> _fileMenu(GitFileStatus file, Offset position) async {
    final path = session.git.absolute(file.path);
    final choice = await showIdeMenu<String>(context, position, [
      if (file.conflict)
        ideMenuItem('merge', 'Resolve conflicts…', icon: Icons.call_merge),
      if (!file.untracked && !file.conflict)
        ideMenuItem('diff', 'Show diff', icon: Icons.difference_outlined),
      ideMenuItem('open', 'Open file', icon: Icons.open_in_new),
      if (file.staged) ideMenuItem('unstage', 'Unstage', icon: Icons.remove),
      if (file.untracked)
        ideMenuItem(
          'ignore',
          'Add to .gitignore',
          icon: Icons.visibility_off_outlined,
        ),
      ideMenuItem('rollback', 'Rollback…', icon: Icons.undo, destructive: true),
    ]);
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'merge':
        openMergeTab(session, path);
      case 'diff':
        await showGitDiff(context, session, path);
      case 'open':
        await session.editors.openFile(path);
      case 'unstage':
        await session.git.unstage([path]);
      case 'ignore':
        await session.git.addToGitignore(file.path);
      case 'rollback':
        await rollbackFiles(context, session, [path]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final git = session.git;
    if (!git.isRepo) {
      return Column(
        children: [
          const PanelHeader(title: 'Commit'),
          Expanded(
            child: PanelHint(
              git.gitMissing
                  ? 'git was not found on this PC. Install Git for Windows.'
                  : 'This project is not in a git repository.',
              icon: Icons.commit,
              action: git.gitMissing
                  ? null
                  : FilledButton(
                      onPressed: () => initRepository(context, session),
                      child: const Text('Create repository'),
                    ),
            ),
          ),
        ],
      );
    }
    final changes = _changes;
    final conflicts = changes.where((f) => f.conflict).toList();
    final tracked = changes.where((f) => !f.conflict && !f.untracked).toList();
    final untracked = changes.where((f) => f.untracked).toList();
    final checkedCount = _checkedPaths.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          title: 'Commit${changes.isEmpty ? '' : ' (${changes.length})'}',
          actions: [
            IdeIconButton(
              icon: Icons.refresh,
              tooltip: 'Refresh',
              onPressed: git.refresh,
            ),
            IdeIconButton(
              icon: Icons.undo,
              tooltip: 'Rollback selected files',
              onPressed: checkedCount == 0
                  ? null
                  : () => rollbackFiles(context, session, _checkedPaths),
            ),
            IdeIconButton(
              icon: Icons.difference_outlined,
              tooltip: 'Show Diff',
              onPressed: _selectedStatus == null
                  ? null
                  : () => _openDiff(_selectedStatus!),
            ),
            IdeIconButton(
              icon: Icons.inventory_2_outlined,
              tooltip: 'Stash…',
              onPressed: () => stashDialog(context, session),
            ),
            IdeIconButton(
              icon: Icons.folder_outlined,
              tooltip: 'Group by folder',
              active: _byFolder,
              onPressed: () => setState(() => _byFolder = !_byFolder),
            ),
            IdeIconButton(
              icon: Icons.unfold_more,
              tooltip: 'Expand all',
              onPressed: () => setState(_collapsedGroups.clear),
            ),
            IdeIconButton(
              icon: Icons.unfold_less,
              tooltip: 'Collapse all',
              onPressed: () => setState(
                () => _collapsedGroups.addAll(const [
                  'Merge conflicts',
                  'Changes',
                  'Unversioned files',
                ]),
              ),
            ),
          ],
        ),
        if (git.busy != null)
          LinearProgressIndicator(minHeight: 2, color: c.primary),
        if (git.operationInProgress != null)
          Container(
            color: c.warning.withValues(alpha: 0.12),
            padding: const EdgeInsets.symmetric(
              horizontal: XSpace.s3,
              vertical: XSpace.s1,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    conflicts.isEmpty
                        ? 'A ${git.operationInProgress} is in progress.'
                        : 'A ${git.operationInProgress} stopped on ${conflicts.length} conflict${conflicts.length == 1 ? '' : 's'}.',
                    style: XType.support,
                  ),
                ),
                if (conflicts.isEmpty)
                  TextButton(
                    onPressed: () async {
                      final outcome = await git.continueOperation();
                      if (context.mounted && !outcome.ok) {
                        await showGitError(context, outcome.message);
                      }
                    },
                    child: const Text('Continue'),
                  ),
                TextButton(
                  onPressed: () async {
                    final ok = await showXConfirmDialog(
                      context,
                      title: 'Abort the ${git.operationInProgress}?',
                      message:
                          'The branch goes back to how it was before the ${git.operationInProgress} started.',
                      confirmLabel: 'Abort',
                      destructive: true,
                    );
                    if (ok) await git.abortOperation();
                  },
                  child: const Text('Abort'),
                ),
              ],
            ),
          ),
        Expanded(
          child: changes.isEmpty
              ? const PanelHint(
                  'No changes. Commits you make appear in the Git tool window.',
                  icon: Icons.check_circle_outline,
                )
              : ListView(
                  children: [
                    if (conflicts.isNotEmpty)
                      _group(c, 'Merge conflicts', conflicts, checkable: false),
                    if (tracked.isNotEmpty) _group(c, 'Changes', tracked),
                    if (untracked.isNotEmpty)
                      _group(c, 'Unversioned files', untracked),
                  ],
                ),
        ),
        Container(
          padding: const EdgeInsets.all(XSpace.s2),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Checkbox(
                    value: _amend,
                    onChanged: (v) async {
                      final on = v ?? false;
                      setState(() => _amend = on);
                      if (on && _message.text.trim().isEmpty) {
                        _message.text = await git.lastCommitMessage();
                      }
                    },
                  ),
                  const Text('Amend the last commit'),
                  const Spacer(),
                  if (session.ide.settings.commitMessages.isNotEmpty)
                    PopupMenuButton<String>(
                      tooltip: 'Recent messages',
                      icon: const Icon(Icons.history, size: 18),
                      onSelected: (m) => _message.text = m,
                      itemBuilder: (context) => [
                        for (final m in session.ide.settings.commitMessages)
                          PopupMenuItem(
                            value: m,
                            child: Text(
                              m.split('\n').first,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
              TextField(
                controller: _message,
                minLines: 3,
                maxLines: 6,
                style: XType.body.copyWith(color: c.textPrimary),
                decoration: const InputDecoration(
                  hintText: 'Commit message',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: XSpace.s2),
              Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message:
                          '$checkedCount file${checkedCount == 1 ? '' : 's'} selected',
                      child: FilledButton(
                        onPressed: git.busy != null
                            ? null
                            : () => _commit(push: false),
                        child: const Text(
                          'Commit',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: XSpace.s2),
                  Tooltip(
                    message: 'Commit and Push…',
                    child: OutlinedButton.icon(
                      onPressed: git.busy != null
                          ? null
                          : () => _commit(push: true),
                      icon: const Icon(Icons.upload, size: 16),
                      label: const Text('Push'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Opens the diff (or the merge tool for a conflict) of [f].
  void _openDiff(GitFileStatus f) {
    final path = session.git.absolute(f.path);
    if (f.conflict) {
      openMergeTab(session, path);
    } else {
      unawaited(showGitDiff(context, session, path));
    }
  }

  void _setChecked(Iterable<GitFileStatus> files, bool checked) => setState(() {
    for (final f in files) {
      if (checked) {
        _unchecked.remove(f.path);
      } else {
        _unchecked.add(f.path);
      }
    }
  });

  Future<void> _acceptSide(GitFileStatus f, {required bool ours}) async {
    final path = session.git.absolute(f.path);
    final doc = session.documents.find(path);
    final outcome = await session.git.acceptSide(path, ours: ours);
    if (doc != null) await session.documents.reload(doc);
    if (!mounted) return;
    if (outcome.ok) {
      showIdeNotice(
        context,
        '${p.posix.basename(f.path)}: ${ours ? 'your' : 'their'} version kept and marked resolved.',
      );
    } else {
      await showGitError(context, outcome.message);
    }
  }

  /// A changes group ("Changes", "Unversioned Files", "Merge Conflicts"),
  /// flat or by folder, as in Android Studio's Commit tool window.
  Widget _group(
    XColors c,
    String title,
    List<GitFileStatus> files, {
    bool checkable = true,
  }) {
    final allChecked = files.every((f) => !_unchecked.contains(f.path));
    final collapsed = _collapsedGroups.contains(title);
    final rows = <Widget>[];
    if (!collapsed) {
      if (_byFolder) {
        final byFolder = <String, List<GitFileStatus>>{};
        for (final f in files) {
          final dir = p.posix.dirname(f.path);
          (byFolder[dir == '.' ? '' : dir] ??= []).add(f);
        }
        for (final folder in byFolder.keys.toList()..sort()) {
          final key = '$title/$folder';
          final inFolder = byFolder[folder]!;
          if (folder.isNotEmpty) {
            final folderCollapsed = _collapsedGroups.contains(key);
            rows.add(
              IdeRow(
                indent: 14,
                onTap: () => setState(
                  () => folderCollapsed
                      ? _collapsedGroups.remove(key)
                      : _collapsedGroups.add(key),
                ),
                child: Row(
                  children: [
                    Icon(
                      folderCollapsed ? Icons.chevron_right : Icons.expand_more,
                      size: 15,
                      color: c.textMuted,
                    ),
                    if (checkable)
                      SizedBox(
                        width: 28,
                        child: Checkbox(
                          value: inFolder.every(
                            (f) => !_unchecked.contains(f.path),
                          ),
                          visualDensity: VisualDensity.compact,
                          onChanged: (v) => _setChecked(inFolder, v ?? false),
                        ),
                      ),
                    Icon(Icons.folder, size: 14, color: c.textSecondary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(folder, overflow: TextOverflow.ellipsis),
                    ),
                    Text(
                      '${inFolder.length}',
                      style: XType.statusMeta.copyWith(color: c.textMuted),
                    ),
                  ],
                ),
              ),
            );
            if (folderCollapsed) continue;
          }
          for (final f in inFolder) {
            rows.add(
              _fileRow(
                c,
                f,
                checkable: checkable,
                indent: folder.isEmpty ? 14 : 34,
                showFolder: false,
              ),
            );
          }
        }
      } else {
        for (final f in files) {
          rows.add(
            _fileRow(c, f, checkable: checkable, indent: 14, showFolder: true),
          );
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdeRow(
          onTap: () => setState(
            () => collapsed
                ? _collapsedGroups.remove(title)
                : _collapsedGroups.add(title),
          ),
          child: Row(
            children: [
              Icon(
                collapsed ? Icons.chevron_right : Icons.expand_more,
                size: 15,
                color: c.textMuted,
              ),
              if (checkable)
                SizedBox(
                  width: 28,
                  child: Checkbox(
                    value: allChecked,
                    visualDensity: VisualDensity.compact,
                    onChanged: (v) => _setChecked(files, v ?? false),
                  ),
                ),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: XSpace.s2),
              Text(
                '${files.length} file${files.length == 1 ? '' : 's'}',
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
            ],
          ),
        ),
        ...rows,
      ],
    );
  }

  Widget _fileRow(
    XColors c,
    GitFileStatus f, {
    required bool checkable,
    required double indent,
    required bool showFolder,
  }) {
    final color = switch (f.state) {
      GitFileState.added => c.success,
      GitFileState.untracked => c.warning,
      GitFileState.conflicted || GitFileState.deleted => c.error,
      _ => c.info,
    };
    return IdeRow(
      selected: _selected == f.path,
      indent: indent,
      onTap: () => setState(() => _selected = f.path),
      onDoubleTap: () => _openDiff(f),
      onSecondaryTap: (position) {
        setState(() => _selected = f.path);
        unawaited(_fileMenu(f, position));
      },
      child: Row(
        children: [
          if (checkable)
            SizedBox(
              width: 28,
              child: Checkbox(
                value: !_unchecked.contains(f.path),
                visualDensity: VisualDensity.compact,
                onChanged: (v) => _setChecked([f], v ?? false),
              ),
            ),
          Icon(iconForFile(f.path), size: 14, color: color),
          const SizedBox(width: 6),
          // A conflict row keeps its name readable next to its buttons:
          // the folder text gives way first.
          Flexible(
            flex: f.conflict ? 4 : 1,
            child: Text(
              p.posix.basename(f.path),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: _selected == f.path ? null : color),
            ),
          ),
          const SizedBox(width: XSpace.s2),
          Expanded(
            child: Text(
              showFolder && !f.conflict && p.posix.dirname(f.path) != '.'
                  ? p.posix.dirname(f.path)
                  : '',
              overflow: TextOverflow.ellipsis,
              style: XType.statusMeta.copyWith(color: c.textMuted),
            ),
          ),
          if (secretReason(f.path) != null)
            Tooltip(
              message: 'Looks like a secret: ${secretReason(f.path)}',
              child: Icon(Icons.key, size: 14, color: c.error),
            ),
          if (f.conflict) ...[
            _miniButton(
              'Yours',
              'Accept Yours: keep your version of the whole file',
              () => _acceptSide(f, ours: true),
            ),
            _miniButton(
              'Theirs',
              'Accept Theirs: take their version of the whole file',
              () => _acceptSide(f, ours: false),
            ),
            _miniButton('Merge…', 'Open the merge tool', () => _openDiff(f)),
          ],
        ],
      ),
    );
  }

  Widget _miniButton(String label, String tooltip, VoidCallback onPressed) =>
      Tooltip(
        message: tooltip,
        child: TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            minimumSize: const Size(0, 22),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: XType.statusMeta,
          ),
          onPressed: onPressed,
          child: Text(label),
        ),
      );
}
