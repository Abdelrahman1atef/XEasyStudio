import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/vcs/git_models.dart';
import '../../src/vcs/git_service.dart';
import '../../src/vcs/secret_files.dart';
import '../../src/workbench/actions.dart';
import '../../src/workbench/ide_settings.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/documents.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'diff_view.dart';

/// Git actions shared by menus, the toolbar and the tool windows
/// (spec 044 §3.7). Danger levels: safe actions run at once, careful ones
/// confirm, destructive ones confirm in red and say what is lost.

bool _gitReady(
  BuildContext context,
  ProjectSession session, {
  bool write = true,
}) {
  final git = session.git;
  if (git.gitMissing || session.ide.environment.git == null) {
    showIdeNotice(
      context,
      'git was not found. Install Git for Windows, or choose git in Settings → Environment.',
    );
    return false;
  }
  if (!git.isRepo) {
    showIdeNotice(
      context,
      'This project is not in a git repository. Use Git → Create repository.',
    );
    return false;
  }
  if (write && !session.trusted) {
    showIdeNotice(
      context,
      '${ProjectSession.safeModeReason} (git hooks are project code.)',
    );
    return false;
  }
  if (git.busy != null) {
    showIdeNotice(context, 'Wait: ${git.busy}');
    return false;
  }
  return true;
}

void _report(BuildContext context, GitOutcome outcome, String success) {
  if (!context.mounted) return;
  if (outcome.ok) {
    showIdeNotice(context, success);
  } else {
    unawaited(showGitError(context, outcome.message));
  }
}

/// Shows git's own error text (spec 044 §8: "show git's output").
Future<void> showGitError(BuildContext context, String message) =>
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('git reported a problem'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: SelectableText(
              message.isEmpty ? 'No details.' : message,
              style: XType.mono,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );

/// Diff of a changed file: HEAD (or the index) against the working copy.
Future<void> showGitDiff(
  BuildContext context,
  ProjectSession session,
  String path,
) async {
  final git = session.git;
  final status = git.statusOf(path);
  final base = status != null && status.untracked
      ? ''
      : (await git.fileAt('HEAD', path) ?? '');
  // The working copy as a live document, so each change can be reverted
  // from the diff (Android Studio's ">>" arrows).
  Document? document;
  if (File(path).existsSync()) {
    try {
      document = await session.documents.open(path);
    } on Object {
      document = null;
    }
  }
  final current = document?.text ?? '';
  if (!context.mounted) return;
  openDiffTab(
    session,
    title: '${p.basename(path)} (HEAD ↔ working copy)',
    leftTitle: 'HEAD',
    rightTitle: 'Working copy',
    left: base,
    right: current,
    rightDocument: document,
    rightPath: File(path).existsSync() ? path : null,
  );
}

/// Rollback (discard) changes: careful, then the files go back to HEAD.
Future<void> rollbackFiles(
  BuildContext context,
  ProjectSession session,
  List<String> paths,
) async {
  if (paths.isEmpty || !_gitReady(context, session)) return;
  final git = session.git;
  final newFiles = paths
      .where((f) => git.statusOf(f)?.untracked ?? false)
      .length;
  final ok = await showXConfirmDialog(
    context,
    title: 'Rollback ${paths.length} file${paths.length == 1 ? '' : 's'}?',
    message:
        'Changes since the last commit are lost${newFiles > 0 ? ', and $newFiles new file${newFiles == 1 ? ' is' : 's are'} deleted' : ''}. '
        'Local history still keeps the versions you saved.',
    confirmLabel: 'Rollback',
    destructive: true,
    details: [
      for (final f in paths.take(8)) Text(p.relative(f, from: session.root)),
    ],
  );
  if (!ok || !context.mounted) return;
  for (final path in paths) {
    final doc = session.documents.find(path);
    if (doc != null && File(path).existsSync()) {
      await session.history?.record(path, doc.text);
    }
  }
  final outcome = await git.discard(paths);
  for (final path in paths) {
    final doc = session.documents.find(path);
    if (doc != null && File(path).existsSync()) {
      await session.documents.reload(doc);
    }
  }
  if (context.mounted) _report(context, outcome, 'Rolled back.');
}

/// Requests to the Git log view (a file to filter on).
final Expando<ValueNotifier<String?>> _logRequests = Expando();
ValueNotifier<String?> gitLogRequest(ProjectSession s) =>
    _logRequests[s] ??= ValueNotifier(null);

void openGitLogForFile(ProjectSession session, String path) {
  gitLogRequest(session).value = path;
  session.layout.open('git', ToolWindowSide.bottom);
}

/// Update project (Ctrl+T): pull by merge or rebase, as set in Settings.
Future<void> updateProject(BuildContext context, ProjectSession session) async {
  if (!_gitReady(context, session)) return;
  if (session.git.status.upstream == null) {
    showIdeNotice(context, 'This branch has no upstream yet: push it first.');
    return;
  }
  await session.documents.saveAll();
  final rebase = session.ide.settings.pullMode == PullMode.rebase;
  final outcome = await session.git.pull(rebase: rebase);
  if (context.mounted) _report(context, outcome, 'Project updated.');
}

/// Push (Ctrl+Shift+K): shows the commits first; force only "with lease".
Future<void> pushDialog(BuildContext context, ProjectSession session) async {
  if (!_gitReady(context, session)) return;
  final git = session.git;
  final branch = git.status.branch;
  if (branch == null) {
    showIdeNotice(context, 'HEAD is detached: check out a branch to push.');
    return;
  }
  final commits = await git.outgoingCommits();
  final remotes = await git.remotes();
  if (!context.mounted) return;
  if (remotes.isEmpty) {
    showIdeNotice(
      context,
      'This repository has no remote. Add one with "git remote add origin <url>" in the terminal.',
    );
    return;
  }
  var force = false;
  var remote = remotes.contains('origin') ? 'origin' : remotes.first;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final c = XTheme.of(context).colors;
        return AlertDialog(
          title: Text(
            'Push $branch → ${git.status.upstream ?? '$remote/$branch (new)'}',
          ),
          content: SizedBox(
            width: 560,
            height: 340,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (git.status.upstream == null && remotes.length > 1)
                  DropdownButton<String>(
                    value: remote,
                    items: [
                      for (final r in remotes)
                        DropdownMenuItem(value: r, child: Text(r)),
                    ],
                    onChanged: (v) => setState(() => remote = v ?? remote),
                  ),
                Text(
                  commits.isEmpty
                      ? 'No new commits to push.'
                      : '${commits.length} commit${commits.length == 1 ? '' : 's'} to push:',
                  style: XType.body,
                ),
                const SizedBox(height: XSpace.s2),
                Expanded(
                  child: ListView(
                    children: [
                      for (final commit in commits)
                        ListTile(
                          dense: true,
                          title: Text(
                            commit.subject,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${commit.shortHash} · ${commit.author}',
                          ),
                        ),
                    ],
                  ),
                ),
                CheckboxListTile(
                  value: force,
                  onChanged: (v) => setState(() => force = v ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Force push (with lease)'),
                  subtitle: force
                      ? Text(
                          'Replaces the remote branch with yours. Commits others pushed since your last fetch make it fail instead of being lost.',
                          style: XType.support.copyWith(color: c.error),
                        )
                      : null,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: force
                  ? FilledButton.styleFrom(backgroundColor: c.error)
                  : null,
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(force ? 'Force push' : 'Push'),
            ),
          ],
        );
      },
    ),
  );
  if (go != true || !context.mounted) return;
  final outcome = await git.push(force: force, remote: remote);
  if (context.mounted) _report(context, outcome, 'Pushed $branch.');
}

/// Stash and unstash.
Future<void> stashDialog(BuildContext context, ProjectSession session) async {
  if (!_gitReady(context, session)) return;
  final git = session.git;
  final stashes = await git.stashes();
  if (!context.mounted) return;
  final message = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => AlertDialog(
        title: const Text('Stash'),
        content: SizedBox(
          width: 560,
          height: 360,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: message,
                      decoration: const InputDecoration(
                        labelText: 'Message for a new stash',
                      ),
                    ),
                  ),
                  const SizedBox(width: XSpace.s2),
                  FilledButton(
                    onPressed: git.status.changes.isEmpty
                        ? null
                        : () async {
                            await session.documents.saveAll();
                            final outcome = await git.stash(message.text);
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                            if (context.mounted) {
                              _report(context, outcome, 'Changes stashed.');
                            }
                          },
                    child: const Text('Stash changes'),
                  ),
                ],
              ),
              const SizedBox(height: XSpace.s3),
              Text(
                stashes.isEmpty ? 'No stashes.' : 'Stashes',
                style: XType.card,
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (final stash in stashes)
                      ListTile(
                        dense: true,
                        title: Text(
                          stash.message,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${stash.ref} · ${stash.time.toLocal().toString().substring(0, 16)}',
                        ),
                        trailing: Wrap(
                          children: [
                            TextButton(
                              onPressed: () async {
                                final outcome = await git.stashPop(stash.ref);
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                if (context.mounted) {
                                  _report(context, outcome, 'Unstashed.');
                                }
                              },
                              child: const Text('Pop'),
                            ),
                            TextButton(
                              onPressed: () async {
                                final outcome = await git.stashApply(stash.ref);
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                if (context.mounted) {
                                  _report(context, outcome, 'Stash applied.');
                                }
                              },
                              child: const Text('Apply'),
                            ),
                            TextButton(
                              onPressed: () async {
                                final ok = await showXConfirmDialog(
                                  dialogContext,
                                  title: 'Drop ${stash.ref}?',
                                  message: 'The stashed changes are lost.',
                                  confirmLabel: 'Drop',
                                  destructive: true,
                                );
                                if (!ok) return;
                                final outcome = await git.stashDrop(stash.ref);
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                if (context.mounted) {
                                  _report(context, outcome, 'Stash dropped.');
                                }
                              },
                              child: const Text('Drop'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    ),
  );
  disposeAfterClose([message]);
}

/// git init in the project folder.
Future<void> initRepository(
  BuildContext context,
  ProjectSession session,
) async {
  if (session.ide.environment.git == null) {
    showIdeNotice(context, 'git was not found. Install Git for Windows first.');
    return;
  }
  if (!session.trusted) {
    showIdeNotice(context, ProjectSession.safeModeReason);
    return;
  }
  final outcome = await session.git.init();
  if (!context.mounted) return;
  if (outcome.ok && !File(p.join(session.root, '.gitignore')).existsSync()) {
    final add = await showXConfirmDialog(
      context,
      title: 'Add a .gitignore?',
      message: 'The usual Flutter .gitignore, with signing secrets (.p8, .p12, .env…) ignored.',
      confirmLabel: 'Add .gitignore',
    );
    if (add) {
      await File(p.join(session.root, '.gitignore'))
          .writeAsString(flutterGitignore);
      await session.git.refresh();
    }
  }
  if (context.mounted) _report(context, outcome, 'Repository created.');
}

/// Clone a repository into a folder the user picks; returns its path.
Future<String?> cloneRepository(
  BuildContext context,
  ProjectSession? any,
  GitService Function(String root) gitFor,
) async {
  final url = TextEditingController();
  final folder = TextEditingController();
  String? parent;
  final result = await showDialog<({String url, String parent, String name})>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Clone a repository'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: url,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'URL',
                  hintText: 'https://github.com/you/app.git',
                ),
                onChanged: (v) {
                  final name = p.basenameWithoutExtension(
                    v.trim().replaceAll(RegExp(r'[\\/]+$'), ''),
                  );
                  setState(() => folder.text = name);
                },
              ),
              const SizedBox(height: XSpace.s3),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      parent ?? 'Choose where to put it',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final dir = await getDirectoryPath(
                        confirmButtonText: 'Choose',
                      );
                      if (dir != null) setState(() => parent = dir);
                    },
                    child: const Text('Choose folder…'),
                  ),
                ],
              ),
              TextField(
                controller: folder,
                decoration: const InputDecoration(labelText: 'Folder name'),
              ),
              const SizedBox(height: XSpace.s2),
              Text(
                'Sign-in, if the repository needs it, is handled by Git Credential Manager in its own window.',
                style: XType.support,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed:
                url.text.trim().isEmpty ||
                    parent == null ||
                    folder.text.trim().isEmpty
                ? null
                : () => Navigator.of(context).pop((
                    url: url.text.trim(),
                    parent: parent!,
                    name: folder.text.trim(),
                  )),
            child: const Text('Clone'),
          ),
        ],
      ),
    ),
  );
  disposeAfterClose([url, folder]);
  if (result == null || !context.mounted) return null;
  final target = p.join(result.parent, result.name);
  if (Directory(target).existsSync() &&
      Directory(target).listSync().isNotEmpty) {
    showIdeNotice(
      context,
      'The folder $target already exists and is not empty.',
    );
    return null;
  }
  final git = gitFor(result.parent);
  showIdeNotice(context, 'Cloning ${result.url}…');
  final clone = await git.clone(result.url, result.parent, result.name);
  git.dispose();
  if (!context.mounted) return null;
  if (!clone.outcome.ok) {
    await showGitError(context, clone.outcome.message);
    return null;
  }
  return clone.path;
}

/// The branches popup (toolbar branch button), laid out like Android
/// Studio's: actions first, then local and remote branches with their
/// incoming/outgoing counts; a branch's actions open next to its row.
Future<void> showBranchesPopup(
  BuildContext context,
  ProjectSession session,
) async {
  if (!_gitReady(context, session, write: false)) return;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black12,
    builder: (_) => _BranchesDialog(session: session),
  );
}

/// "↑2 ↓1" from git's `[ahead 2, behind 1]`.
String trackArrows(String track) {
  final ahead = RegExp(r'ahead (\d+)').firstMatch(track)?.group(1);
  final behind = RegExp(r'behind (\d+)').firstMatch(track)?.group(1);
  if (track.contains('gone')) return 'gone';
  return [
    if (ahead != null) '↑$ahead',
    if (behind != null) '↓$behind',
  ].join(' ');
}

Future<bool> _runGit(
  BuildContext context,
  ProjectSession session,
  Future<GitOutcome> Function() op,
  String success,
) async {
  if (!session.trusted) {
    showIdeNotice(context, ProjectSession.safeModeReason);
    return false;
  }
  await session.documents.saveAll();
  final outcome = await op();
  if (!context.mounted) return outcome.ok;
  if (outcome.ok) {
    showIdeNotice(context, success);
  } else {
    await showGitError(context, outcome.message);
  }
  return outcome.ok;
}

/// Asks for a new branch name and creates it from [from] (HEAD when null).
Future<void> newBranchDialog(
  BuildContext context,
  ProjectSession session, {
  String? from,
}) async {
  final name = await showTextPrompt(
    context,
    title: from == null ? 'New branch' : 'New branch from $from',
    label: 'Branch name',
    okLabel: 'Create and check out',
    validate: (v) =>
        RegExp(r'^[A-Za-z0-9._/\-]+$').hasMatch(v.trim()) && !v.contains('..')
        ? null
        : 'Use letters, digits, ., _, - and /.',
  );
  if (name == null || !context.mounted) return;
  await _runGit(
    context,
    session,
    () => session.git.createBranch(name.trim(), startPoint: from),
    'Created ${name.trim()}.',
  );
}

/// A branch's actions (Android Studio's branch submenu), at [position].
/// Returns whether something ran.
Future<bool> showBranchMenu(
  BuildContext context,
  ProjectSession session,
  GitBranch branch,
  Offset position,
) async {
  final git = session.git;
  final current = git.currentBranch?.name;
  final name = branch.name;
  final choice = await showIdeMenu<String>(context, position, [
    if (!branch.current)
      ideMenuItem('checkout', 'Checkout', icon: Icons.call_split),
    ideMenuItem('newFrom', "New Branch from '$name'…", icon: Icons.add),
    if (!branch.current && current != null) ...[
      ideMenuItem(
        'compare',
        "Compare with '$current'",
        icon: Icons.compare_arrows,
      ),
      const PopupMenuDivider(),
      ideMenuItem(
        'rebase',
        "Rebase '$current' onto '$name'",
        icon: Icons.low_priority,
      ),
      ideMenuItem(
        'merge',
        "Merge '$name' into '$current'",
        icon: Icons.call_merge,
      ),
    ],
    if (branch.current) ...[
      const PopupMenuDivider(),
      ideMenuItem('update', 'Update', icon: Icons.download),
      ideMenuItem('push', 'Push…', icon: Icons.upload),
    ],
    const PopupMenuDivider(),
    if (branch.isLocal)
      ideMenuItem('rename', 'Rename…', icon: Icons.drive_file_rename_outline),
    if (!branch.current && (branch.isLocal || branch.isRemote))
      ideMenuItem(
        'delete',
        branch.isRemote ? 'Delete on the remote…' : 'Delete…',
        icon: Icons.delete_outline,
        destructive: true,
      ),
  ]);
  if (!context.mounted || choice == null) return false;
  switch (choice) {
    case 'checkout':
      final local = branch.isRemote ? branch.localName : name;
      return _runGit(
        context,
        session,
        () =>
            branch.isRemote &&
                !git.branches.any((b) => b.isLocal && b.name == local)
            ? git.checkoutRemote(branch)
            : git.checkout(local),
        'Checked out $local.',
      );
    case 'newFrom':
      await newBranchDialog(context, session, from: name);
      return true;
    case 'compare':
      gitLogRequest(session).value = '@range:$current..$name';
      session.layout.open('git', ToolWindowSide.bottom);
      return true;
    case 'merge':
      final ok = await showXConfirmDialog(
        context,
        title: "Merge '$name' into '$current'?",
        message: 'Conflicts, if any, are listed in the Commit tool window.',
        confirmLabel: 'Merge',
      );
      if (!ok || !context.mounted) return false;
      return _runGit(context, session, () => git.merge(name), 'Merged $name.');
    case 'rebase':
      final ok = await showXConfirmDialog(
        context,
        title: "Rebase '$current' onto '$name'?",
        message:
            'Rewrites the commits of $current on top of $name. Do not rebase commits others already pulled.',
        confirmLabel: 'Rebase',
      );
      if (!ok || !context.mounted) return false;
      return _runGit(
        context,
        session,
        () => git.rebase(name),
        'Rebased onto $name.',
      );
    case 'update':
      await updateProject(context, session);
      return true;
    case 'push':
      await pushDialog(context, session);
      return true;
    case 'rename':
      final newName = await showTextPrompt(
        context,
        title: 'Rename $name',
        label: 'New name',
        initial: name,
        okLabel: 'Rename',
      );
      if (newName == null || newName.trim() == name || !context.mounted) {
        return false;
      }
      return _runGit(
        context,
        session,
        () => git.renameBranch(name, newName.trim()),
        'Renamed to ${newName.trim()}.',
      );
    case 'delete':
      final ok = await showXConfirmDialog(
        context,
        title: 'Delete $name?',
        message: branch.isRemote
            ? 'Deletes the branch on the remote for everyone.'
            : 'Commits only on this branch become unreachable (git keeps them for a while).',
        confirmLabel: 'Delete',
        destructive: true,
      );
      if (!ok || !context.mounted) return false;
      return _runGit(
        context,
        session,
        () => branch.isRemote
            ? git.deleteRemoteBranch(branch)
            : git.deleteBranch(name, force: true),
        'Deleted $name.',
      );
  }
  return false;
}

class _BranchesDialog extends StatefulWidget {
  const _BranchesDialog({required this.session});
  final ProjectSession session;

  @override
  State<_BranchesDialog> createState() => _BranchesDialogState();
}

class _BranchesDialogState extends State<_BranchesDialog> {
  final _filter = TextEditingController();
  int? _hover;

  ProjectSession get session => widget.session;
  GitService get git => session.git;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop();

  Future<void> _action(Future<void> Function(BuildContext root) run) async {
    final root = Navigator.of(context, rootNavigator: true).context;
    _close();
    await run(root);
  }

  Widget _actionRow(
    XColors c,
    IconData icon,
    String label,
    String? shortcut,
    VoidCallback onTap, {
    Color? color,
  }) => IdeRow(
    height: 30,
    onTap: onTap,
    child: Row(
      children: [
        Icon(icon, size: 16, color: color ?? c.textSecondary),
        const SizedBox(width: XSpace.s2),
        Expanded(child: Text(label)),
        if (shortcut != null)
          Text(shortcut, style: XType.statusMeta.copyWith(color: c.textMuted)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final keymap = session.ide.keymap;
    final filter = _filter.text.toLowerCase();
    bool shown(GitBranch b) =>
        filter.isEmpty || b.name.toLowerCase().contains(filter);
    final local = git.branches.where((b) => b.isLocal && shown(b)).toList()
      ..sort(
        (a, b) => a.current ? -1 : (b.current ? 1 : a.name.compareTo(b.name)),
      );
    final remote = git.branches.where((b) => b.isRemote && shown(b)).toList();
    final tags = git.branches
        .where((b) => b.isTag && shown(b))
        .take(30)
        .toList();
    var index = 0;
    Widget branchRow(GitBranch b) {
      final i = index++;
      final arrows = trackArrows(b.track);
      return MouseRegion(
        onEnter: (_) => setState(() => _hover = i),
        onExit: (_) => setState(() => _hover = null),
        child: GestureDetector(
          onSecondaryTapUp: (d) =>
              showBranchMenu(context, session, b, d.globalPosition).then((ran) {
                if (ran && mounted) _close();
              }),
          child: IdeRow(
            height: 28,
            onTap: () {
              final box = context.findRenderObject() as RenderBox?;
              final row = box == null
                  ? Offset.zero
                  : box.localToGlobal(Offset(box.size.width - 8, 0));
              final pointer = _lastPointer ?? row;
              showBranchMenu(context, session, b, pointer).then((ran) {
                if (ran && mounted) _close();
              });
            },
            child: Listener(
              onPointerDown: (e) => _lastPointer = e.position,
              child: Row(
                children: [
                  Icon(
                    b.current
                        ? Icons.sell
                        : (b.isTag ? Icons.sell_outlined : Icons.call_split),
                    size: 14,
                    color: b.current ? c.warning : c.textMuted,
                  ),
                  const SizedBox(width: XSpace.s2),
                  Expanded(
                    child: Text(
                      b.isRemote ? b.name : b.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: b.current ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  if (arrows.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: XSpace.s2),
                      child: Text(
                        arrows,
                        style: XType.statusMeta.copyWith(
                          color: arrows == 'gone' ? c.error : c.info,
                        ),
                      ),
                    ),
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: _hover == i
                        ? c.textPrimary
                        : c.textMuted.withValues(alpha: 0.4),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget header(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(
        XSpace.s3,
        XSpace.s3,
        XSpace.s3,
        XSpace.s1,
      ),
      child: Text(
        title,
        style: XType.panelHeading.copyWith(color: c.textMuted),
      ),
    );
    final remotes = <String, List<GitBranch>>{};
    for (final b in remote) {
      final slash = b.name.indexOf('/');
      (remotes[slash < 0 ? b.name : b.name.substring(0, slash)] ??= []).add(b);
    }
    return Dialog(
      alignment: const Alignment(-0.55, -0.85),
      insetPadding: const EdgeInsets.all(XSpace.s4),
      child: SizedBox(
        width: 440,
        height: 600,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(XSpace.s2),
              child: TextField(
                controller: _filter,
                autofocus: true,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: 'Search for branches and actions',
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (filter.isEmpty) ...[
              _actionRow(
                c,
                Icons.download,
                'Update Project…',
                keymap.labelOf(IdeActionIds.updateProject),
                () => _action((ctx) => updateProject(ctx, session)),
                color: c.info,
              ),
              _actionRow(
                c,
                Icons.check,
                'Commit…',
                keymap.labelOf(IdeActionIds.commit),
                () => _action((ctx) async {
                  session.layout.open(
                    'commit',
                    session.layout.sideOf('commit', ToolWindowSide.left),
                  );
                }),
                color: c.success,
              ),
              _actionRow(
                c,
                Icons.upload,
                'Push…',
                keymap.labelOf(IdeActionIds.push),
                () => _action((ctx) => pushDialog(ctx, session)),
                color: c.success,
              ),
              _actionRow(
                c,
                Icons.add,
                'New Branch…',
                null,
                () => _action((ctx) => newBranchDialog(ctx, session)),
              ),
              _actionRow(
                c,
                Icons.commit,
                'Checkout Tag or Revision…',
                null,
                () => _action((ctx) async {
                  final rev = await showTextPrompt(
                    ctx,
                    title: 'Checkout tag or revision',
                    label: 'Tag, branch or commit hash',
                    okLabel: 'Checkout',
                  );
                  if (rev != null && rev.trim().isNotEmpty && ctx.mounted) {
                    await _runGit(
                      ctx,
                      session,
                      () => git.checkout(rev.trim()),
                      'Checked out ${rev.trim()}.',
                    );
                  }
                }),
              ),
              const Divider(height: 1),
            ],
            Expanded(
              child: ListView(
                children: [
                  if (local.isNotEmpty) ...[
                    header('Local'),
                    for (final b in local) branchRow(b),
                  ],
                  for (final entry in remotes.entries) ...[
                    header('Remote: ${entry.key}'),
                    for (final b in entry.value) branchRow(b),
                  ],
                  if (tags.isNotEmpty) ...[
                    header('Tags'),
                    for (final b in tags) branchRow(b),
                  ],
                  if (local.isEmpty && remote.isEmpty && tags.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(XSpace.s4),
                      child: Text('No branches match.'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Offset? _lastPointer;
}
