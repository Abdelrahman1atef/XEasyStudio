import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/vcs/git_graph.dart';
import '../../src/vcs/git_models.dart';
import '../../src/vcs/git_service.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'diff_view.dart';
import 'vcs_actions.dart';

/// The Git tool window (spec 044 §3.7), laid out like Android Studio's:
/// a Log tab (branches on the left, the commit graph in the middle, the
/// selected commit's details on the right) and a Console tab (the git
/// commands the IDE ran for you, with their output).
class GitLogView extends StatefulWidget {
  const GitLogView({super.key, required this.session});

  final ProjectSession session;

  @override
  State<GitLogView> createState() => _GitLogViewState();
}

class _GitLogViewState extends State<GitLogView> {
  int _tab = 0;
  List<GitCommit> _commits = const [];
  List<GraphRow> _graph = const [];
  bool _loading = false;

  /// A branch, a tag or a range (`main..feature`); `null` is all branches.
  String? _branch;
  String? _path;
  final _text = TextEditingController();
  final _author = TextEditingController();
  GitCommit? _selected;
  String _message = '';
  List<GitChangedFile> _files = const [];
  String? _lastOid;
  double _branchesWidth = 220;
  bool _showBranches = true;
  double _detailsWidth = 380;
  final Set<String> _collapsed = {};

  ProjectSession get session => widget.session;
  GitService get git => session.git;

  @override
  void initState() {
    super.initState();
    git.addListener(_onGit);
    gitLogRequest(session).addListener(_onRequest);
    _onRequest();
    unawaited(_load());
  }

  @override
  void dispose() {
    git.removeListener(_onGit);
    gitLogRequest(session).removeListener(_onRequest);
    _text.dispose();
    _author.dispose();
    super.dispose();
  }

  void _onGit() {
    final oid = git.status.oid;
    if (oid != _lastOid) unawaited(_load());
    if (mounted) setState(() {});
  }

  /// "Show history" (a file) or "Compare with" (`@range:a..b`).
  void _onRequest() {
    final request = gitLogRequest(session).value;
    if (request == null) return;
    gitLogRequest(session).value = null;
    if (request.startsWith('@range:')) {
      _branch = request.substring(7);
      _path = null;
    } else {
      _path = request;
    }
    _tab = 0;
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!git.isRepo) return;
    if (mounted) setState(() => _loading = true);
    _lastOid = git.status.oid;
    final commits = await git.log(
      branch: _branch,
      text: _text.text.trim(),
      author: _author.text.trim(),
      path: _path,
    );
    if (!mounted) return;
    setState(() {
      _commits = commits;
      _graph = layoutGraph(commits);
      _loading = false;
    });
  }

  Future<void> _select(GitCommit commit) async {
    setState(() {
      _selected = commit;
      _files = const [];
      _message = commit.subject;
    });
    final message = await git.commitMessage(commit.hash);
    final files = await git.changedFiles(commit.hash);
    if (!mounted || _selected != commit) return;
    setState(() {
      _message = message;
      _files = files;
    });
  }

  Future<void> _showFileDiff(GitCommit commit, GitChangedFile file) async {
    final parent = commit.parents.firstOrNull;
    final path = git.absolute(file.path);
    final oldPath = git.absolute(file.origPath ?? file.path);
    final before = parent == null
        ? ''
        : (await git.fileAt(parent, oldPath) ?? '');
    final after = file.status == 'D'
        ? ''
        : (await git.fileAt(commit.hash, path) ?? '');
    if (!mounted) return;
    openDiffTab(
      session,
      title: '${p.posix.basename(file.path)} @ ${commit.shortHash}',
      leftTitle: parent == null ? '(none)' : parent.substring(0, 8),
      rightTitle: commit.shortHash,
      left: before,
      right: after,
    );
  }

  Future<void> _commitMenu(GitCommit commit, Offset position) async {
    final choice = await showIdeMenu<String>(context, position, [
      ideMenuItem('copy', 'Copy Revision Number', icon: Icons.copy),
      const PopupMenuDivider(),
      ideMenuItem('checkout', 'Checkout Revision', icon: Icons.call_split),
      ideMenuItem('branch', 'New Branch…', icon: Icons.add),
      ideMenuItem('tag', 'New Tag…', icon: Icons.sell_outlined),
      const PopupMenuDivider(),
      ideMenuItem('cherry', 'Cherry-Pick', icon: Icons.content_paste_go),
      ideMenuItem('revert', 'Revert Commit', icon: Icons.undo),
      ideMenuItem(
        'soft',
        'Reset Current Branch to Here (soft)',
        icon: Icons.restart_alt,
      ),
      ideMenuItem(
        'mixed',
        'Reset Current Branch to Here (mixed)',
        icon: Icons.restart_alt,
      ),
      ideMenuItem(
        'hard',
        'Reset Current Branch to Here (hard)…',
        icon: Icons.warning_amber_rounded,
        destructive: true,
      ),
    ]);
    if (!mounted || choice == null) return;
    if (choice == 'copy') {
      copyWithNotice(context, commit.hash, 'Hash copied');
      return;
    }
    if (!session.trusted) {
      showIdeNotice(context, ProjectSession.safeModeReason);
      return;
    }
    GitOutcome? outcome;
    switch (choice) {
      case 'checkout':
        final ok = await showXConfirmDialog(
          context,
          title: 'Checkout ${commit.shortHash}?',
          message: 'HEAD becomes detached at this commit. Create a branch to keep new work.',
          confirmLabel: 'Checkout',
        );
        if (ok) outcome = await git.checkout(commit.hash);
      case 'branch':
        final name = await showTextPrompt(
          context,
          title: 'New branch at ${commit.shortHash}',
          label: 'Branch name',
          okLabel: 'Create and check out',
        );
        if (name != null && name.trim().isNotEmpty) {
          outcome = await git.createBranch(
            name.trim(),
            startPoint: commit.hash,
          );
        }
      case 'tag':
        final name = await showTextPrompt(
          context,
          title: 'New tag at ${commit.shortHash}',
          label: 'Tag name',
          okLabel: 'Create tag',
        );
        if (name != null && name.trim().isNotEmpty) {
          outcome = await git.tag(name.trim(), commit: commit.hash);
        }
      case 'cherry':
        outcome = await git.cherryPick(commit.hash);
      case 'revert':
        outcome = await git.revertCommit(commit.hash);
      case 'soft' || 'mixed':
        final ok = await showXConfirmDialog(
          context,
          title: 'Reset to ${commit.shortHash}?',
          message: 'Commits after this one leave the branch; their changes stay in your files.',
          confirmLabel: 'Reset',
        );
        if (ok) {
          outcome = await git.reset(
            commit.hash,
            choice == 'soft' ? ResetMode.soft : ResetMode.mixed,
          );
        }
      case 'hard':
        final ok = await showXConfirmDialog(
          context,
          title: 'Hard reset to ${commit.shortHash}?',
          message: 'Commits after this one leave the branch, and every uncommitted change in your files is lost.',
          confirmLabel: 'Reset and discard',
          destructive: true,
        );
        if (ok) outcome = await git.reset(commit.hash, ResetMode.hard);
    }
    if (outcome != null && mounted) {
      if (outcome.ok) {
        showIdeNotice(context, 'Done.');
      } else {
        await showGitError(context, outcome.message);
      }
    }
  }

  void _filterBranch(String? name) {
    _branch = name;
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    if (!git.isRepo) {
      return PanelHint(
        git.gitMissing
            ? 'git was not found on this PC.'
            : 'This project is not in a git repository.',
        icon: Icons.account_tree_outlined,
      );
    }
    return Column(
      children: [
        Container(
          height: 28,
          decoration: BoxDecoration(
            color: c.toolbar,
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              for (final (i, label) in [(0, 'Log'), (1, 'Console')])
                InkWell(
                  onTap: () => setState(() => _tab = i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: _tab == i ? c.primary : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Text(
                      label,
                      style: XType.toolbar.copyWith(
                        color: _tab == i ? c.textPrimary : c.textSecondary,
                      ),
                    ),
                  ),
                ),
              const Spacer(),
              if (git.busy != null)
                Padding(
                  padding: const EdgeInsets.only(right: XSpace.s3),
                  child: Text(
                    git.busy!,
                    style: XType.statusMeta.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          ),
        ),
        if (_loading || git.busy != null)
          LinearProgressIndicator(minHeight: 2, color: c.primary),
        Expanded(child: _tab == 0 ? _logTab(c) : _GitConsole(git: git)),
      ],
    );
  }

  /// The three panes fit the width: the side panes shrink first, then the
  /// branches pane folds away (a button brings it back), so the commit
  /// list keeps room on small windows.
  Widget _logTab(XColors c) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      const minTable = 420.0;
      // clamp() throws when the upper bound is under the lower one.
      double fit(double want, double min, double max) =>
          max < min ? min : want.clamp(min, max);
      var branches = _showBranches
          ? fit(_branchesWidth, 150, width * 0.28)
          : 0.0;
      var details = fit(_detailsWidth, 220, width * 0.36);
      if (width - branches - details - 12 < minTable) {
        details = fit(width - branches - 12 - minTable, 200, details);
      }
      if (width - branches - details - 12 < minTable) branches = 0;
      final showDetails = width - branches - details - 12 >= 260;
      return Row(
        children: [
          if (branches > 0) ...[
            SizedBox(width: branches, child: _branches(c)),
            Splitter(
              axis: Axis.horizontal,
              onDrag: (d) => setState(
                () => _branchesWidth = (_branchesWidth + d).clamp(150, 420),
              ),
            ),
          ],
          Expanded(child: _commitsTable(c, branchesHidden: branches == 0)),
          if (showDetails) ...[
            Splitter(
              axis: Axis.horizontal,
              onDrag: (d) => setState(
                () => _detailsWidth = (_detailsWidth - d).clamp(220, 700),
              ),
            ),
            SizedBox(width: details, child: _details(c)),
          ],
        ],
      );
    },
  );

  Widget _branches(XColors c) {
    final status = git.status;
    final local = git.branches.where((b) => b.isLocal).toList();
    final remotes = <String, List<GitBranch>>{};
    for (final b in git.branches.where((b) => b.isRemote)) {
      final slash = b.name.indexOf('/');
      (remotes[slash < 0 ? b.name : b.name.substring(0, slash)] ??= []).add(b);
    }
    final tags = git.branches.where((b) => b.isTag).toList();
    Widget group(
      String key,
      String title,
      IconData icon,
      List<GitBranch> list,
    ) {
      final collapsed = _collapsed.contains(key);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IdeRow(
            onTap: () => setState(
              () => collapsed ? _collapsed.remove(key) : _collapsed.add(key),
            ),
            child: Row(
              children: [
                Icon(
                  collapsed ? Icons.chevron_right : Icons.expand_more,
                  size: 15,
                  color: c.textMuted,
                ),
                const SizedBox(width: 4),
                Icon(icon, size: 14, color: c.textMuted),
                const SizedBox(width: 6),
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          if (!collapsed)
            for (final b in list)
              IdeRow(
                indent: 26,
                selected: _branch == b.name,
                onTap: () => _filterBranch(_branch == b.name ? null : b.name),
                onSecondaryTap: (position) =>
                    showBranchMenu(context, session, b, position),
                child: Tooltip(
                  message:
                      '${b.name}${b.subject.isEmpty ? '' : '\n${b.hash}  ${b.subject}'}',
                  waitDuration: const Duration(milliseconds: 600),
                  child: Row(
                    children: [
                      Icon(
                        b.current ? Icons.sell : Icons.call_split,
                        size: 13,
                        color: b.current ? c.warning : c.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          b.isRemote ? b.localName : b.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: b.current ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                      if (trackArrows(b.track) case final arrows
                          when arrows.isNotEmpty)
                        Text(
                          arrows,
                          style: XType.statusMeta.copyWith(color: c.info),
                        ),
                    ],
                  ),
                ),
              ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 30,
          padding: const EdgeInsets.only(left: XSpace.s2),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Branches',
                  style: XType.panelHeading.copyWith(color: c.textPrimary),
                ),
              ),
              IdeIconButton(
                icon: Icons.add,
                tooltip: 'New Branch…',
                onPressed: () => newBranchDialog(context, session),
              ),
              IdeIconButton(
                icon: Icons.cloud_download_outlined,
                tooltip: 'Fetch',
                onPressed: () async {
                  final outcome = await git.fetch();
                  if (mounted && !outcome.ok) {
                    await showGitError(context, outcome.message);
                  }
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              IdeRow(
                selected: _branch == null,
                onTap: () => _filterBranch(null),
                child: Row(
                  children: [
                    Icon(
                      Icons.radio_button_checked,
                      size: 13,
                      color: c.success,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'HEAD (Current Branch${status.branch == null ? '' : ': ${status.branch}'})',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              group('local', 'Local', Icons.computer, local),
              for (final entry in remotes.entries)
                group(
                  'remote:${entry.key}',
                  'Remote: ${entry.key}',
                  Icons.cloud_outlined,
                  entry.value,
                ),
              if (tags.isNotEmpty)
                group('tags', 'Tags', Icons.sell_outlined, tags),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filterLabel(XColors c, String text, VoidCallback onClear) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.filter_alt_outlined, size: 14, color: c.textMuted),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          text,
          overflow: TextOverflow.ellipsis,
          style: XType.statusMeta.copyWith(color: c.textPrimary),
        ),
      ),
      IdeIconButton(
        icon: Icons.close,
        iconSize: 14,
        tooltip: 'Clear this filter',
        onPressed: onClear,
      ),
      const SizedBox(width: XSpace.s2),
    ],
  );

  Widget _commitsTable(XColors c, {required bool branchesHidden}) => Column(
    children: [
      Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.border)),
        ),
        child: Row(
          children: [
            IdeIconButton(
              icon: Icons.account_tree_outlined,
              tooltip: branchesHidden ? 'Show branches' : 'Hide branches',
              active: !branchesHidden,
              onPressed: () => setState(() => _showBranches = branchesHidden),
            ),
            Flexible(
              flex: 3,
              child: TextField(
                controller: _text,
                decoration: const InputDecoration(
                  hintText: 'Text or hash',
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 16),
                ),
                onSubmitted: (_) => _load(),
              ),
            ),
            const SizedBox(width: XSpace.s2),
            Flexible(
              flex: 2,
              child: TextField(
                controller: _author,
                decoration: const InputDecoration(
                  hintText: 'User',
                  isDense: true,
                ),
                onSubmitted: (_) => _load(),
              ),
            ),
            IdeIconButton(
              icon: Icons.refresh,
              tooltip: 'Refresh',
              onPressed: _load,
            ),
          ],
        ),
      ),
      // The active filters get their own line, so they stay readable.
      if (_branch != null || _path != null)
        Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
          decoration: BoxDecoration(
            color: c.selection.withValues(alpha: 0.18),
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              if (_branch != null)
                Flexible(
                  child: _filterLabel(
                    c,
                    'Branch: $_branch',
                    () => _filterBranch(null),
                  ),
                ),
              if (_path != null)
                Flexible(
                  child: _filterLabel(c, 'Path: ${p.basename(_path!)}', () {
                    _path = null;
                    unawaited(_load());
                  }),
                ),
            ],
          ),
        ),
      Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
        decoration: BoxDecoration(
          color: c.toolbar,
          border: Border(bottom: BorderSide(color: c.border)),
        ),
        child: LayoutBuilder(
          builder: (context, box) => Row(
            children: [
              Expanded(
                child: Text(
                  'Subject',
                  style: XType.statusMeta.copyWith(color: c.textMuted),
                ),
              ),
              if (box.maxWidth >= 480)
                SizedBox(
                  width: 120,
                  child: Text(
                    'Author',
                    style: XType.statusMeta.copyWith(color: c.textMuted),
                  ),
                ),
              if (box.maxWidth >= 380)
                SizedBox(
                  width: 112,
                  child: Text(
                    'Date',
                    style: XType.statusMeta.copyWith(color: c.textMuted),
                  ),
                ),
            ],
          ),
        ),
      ),
      Expanded(
        child: _commits.isEmpty
            ? PanelHint(_loading ? 'Loading…' : 'No commits match.')
            : ListView.builder(
                itemCount: _commits.length,
                itemExtent: 26,
                itemBuilder: (context, i) => _row(c, i),
              ),
      ),
    ],
  );

  Widget _row(XColors c, int i) {
    final commit = _commits[i];
    final graph = _graph[i];
    final selected = _selected?.hash == commit.hash;
    return IdeRow(
      height: 26,
      selected: selected,
      onTap: () => _select(commit),
      onSecondaryTap: (position) {
        unawaited(_select(commit));
        unawaited(_commitMenu(commit, position));
      },
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            SizedBox(
              width: 14.0 * graph.width.clamp(1, 12) + 8,
              height: 26,
              child: CustomPaint(
                painter: _GraphPainter(graph, [
                  c.primary,
                  c.success,
                  c.warning,
                  c.info,
                  c.error,
                  c.textSecondary,
                ]),
              ),
            ),
            for (final ref in commit.refs.take(3))
              Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color:
                      (ref.startsWith('tag:')
                              ? c.warning
                              : (ref.contains('HEAD') ? c.success : c.info))
                          .withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  ref.replaceFirst('HEAD -> ', ''),
                  overflow: TextOverflow.ellipsis,
                  style: XType.statusMeta.copyWith(
                    color: c.textPrimary,
                    fontSize: 10.5,
                  ),
                ),
              ),
            Expanded(
              child: Text(commit.subject, overflow: TextOverflow.ellipsis),
            ),
            if (box.maxWidth >= 480)
              SizedBox(
                width: 120,
                child: Text(
                  commit.author,
                  overflow: TextOverflow.ellipsis,
                  style: XType.statusMeta.copyWith(
                    color: selected ? null : c.textSecondary,
                  ),
                ),
              ),
            if (box.maxWidth >= 380)
              SizedBox(
                width: 112,
                child: Text(
                  commit.time.toLocal().toString().substring(0, 16),
                  style: XType.statusMeta.copyWith(
                    color: selected ? null : c.textMuted,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _details(XColors c) {
    final commit = _selected;
    if (commit == null) {
      return const PanelHint('Select a commit to see its changes.');
    }
    // Changed files grouped by folder, as in Android Studio.
    final byFolder = <String, List<GitChangedFile>>{};
    for (final f in _files) {
      final dir = p.posix.dirname(f.path);
      (byFolder[dir == '.' ? '' : dir] ??= []).add(f);
    }
    final folders = byFolder.keys.toList()..sort();
    Color statusColor(String s) => switch (s) {
      'A' => c.success,
      'D' => c.error,
      _ => c.info,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_files.length} file${_files.length == 1 ? '' : 's'} changed',
                  style: XType.panelHeading.copyWith(color: c.textPrimary),
                ),
              ),
              IdeIconButton(
                icon: Icons.unfold_less,
                tooltip: 'Collapse all',
                onPressed: () => setState(
                  () => _collapsed.addAll(folders.map((f) => 'dir:$f')),
                ),
              ),
              IdeIconButton(
                icon: Icons.unfold_more,
                tooltip: 'Expand all',
                onPressed: () => setState(
                  () => _collapsed.removeWhere((k) => k.startsWith('dir:')),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          flex: 3,
          child: ListView(
            children: [
              for (final folder in folders) ...[
                if (folder.isNotEmpty)
                  IdeRow(
                    onTap: () => setState(
                      () => _collapsed.contains('dir:$folder')
                          ? _collapsed.remove('dir:$folder')
                          : _collapsed.add('dir:$folder'),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _collapsed.contains('dir:$folder')
                              ? Icons.chevron_right
                              : Icons.expand_more,
                          size: 15,
                          color: c.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.folder, size: 14, color: c.textSecondary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(folder, overflow: TextOverflow.ellipsis),
                        ),
                        Text(
                          '${byFolder[folder]!.length}',
                          style: XType.statusMeta.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                  ),
                if (!_collapsed.contains('dir:$folder'))
                  for (final f in byFolder[folder]!)
                    IdeRow(
                      indent: folder.isEmpty ? 4 : 30,
                      onTap: () => _showFileDiff(commit, f),
                      child: Tooltip(
                        message: f.origPath == null
                            ? f.path
                            : '${f.origPath} → ${f.path}',
                        waitDuration: const Duration(milliseconds: 600),
                        child: Row(
                          children: [
                            Icon(
                              Icons.insert_drive_file_outlined,
                              size: 14,
                              color: statusColor(f.status),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                p.posix.basename(f.path),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: statusColor(f.status)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
              ],
            ],
          ),
        ),
        Container(height: 1, color: c.border),
        Expanded(
          flex: 2,
          child: ListView(
            padding: const EdgeInsets.all(XSpace.s3),
            children: [
              SelectableText(
                _message,
                style: XType.body.copyWith(color: c.textPrimary),
              ),
              const SizedBox(height: XSpace.s2),
              SelectableText(
                '${commit.shortHash} ${commit.author} <${commit.email}> on ${commit.time.toLocal().toString().substring(0, 16)}',
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
              if (commit.refs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: XSpace.s1),
                  child: Text(
                    commit.refs.join(', '),
                    style: XType.statusMeta.copyWith(color: c.info),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The Console tab: every git command the IDE ran for you.
class _GitConsole extends StatelessWidget {
  const _GitConsole({required this.git});

  final GitService git;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final entries = git.console.reversed.toList();
    if (entries.isEmpty) {
      return const PanelHint(
        'Git commands you run from the IDE (commit, checkout, push…) appear here with their output.',
        icon: Icons.terminal,
      );
    }
    return Container(
      color: c.console,
      child: SelectionArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(XSpace.s2),
          itemCount: entries.length,
          itemBuilder: (context, i) {
            final e = entries[i];
            final time = e.time.toLocal().toString().substring(11, 19);
            return Padding(
              padding: const EdgeInsets.only(bottom: XSpace.s2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$time: ${e.command}   (${e.duration.inMilliseconds} ms${e.ok ? '' : ', exit ${e.exitCode}'})',
                    style: XType.console.copyWith(
                      color: e.ok ? c.info : c.error,
                    ),
                  ),
                  if (e.output.isNotEmpty)
                    Text(
                      e.output,
                      style: XType.console.copyWith(
                        color: e.ok ? c.textPrimary : c.error,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.row, this.colors);

  final GraphRow row;
  final List<Color> colors;

  static const _lane = 14.0;

  double _x(int column) => 8 + column * _lane;

  Color _color(int column) => colors[column % colors.length];

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final paint = Paint()
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < row.before.length; i++) {
      final lane = row.before[i];
      if (lane == null) continue;
      paint.color = _color(i);
      final toColumn = lane == row.hash ? row.column : i;
      canvas.drawLine(Offset(_x(i), 0), Offset(_x(toColumn), mid), paint);
    }
    for (var j = 0; j < row.after.length; j++) {
      final lane = row.after[j];
      if (lane == null) continue;
      paint.color = _color(j);
      final from = row.before.indexOf(lane);
      if (from >= 0 && row.before[from] != row.hash) {
        canvas.drawLine(
          Offset(_x(from), mid),
          Offset(_x(j), size.height),
          paint,
        );
      }
      if (row.parents.contains(lane)) {
        canvas.drawLine(
          Offset(_x(row.column), mid),
          Offset(_x(j), size.height),
          paint,
        );
      }
    }
    canvas.drawCircle(
      Offset(_x(row.column), mid),
      4,
      Paint()..color = _color(row.column),
    );
  }

  @override
  bool shouldRepaint(_GraphPainter old) => old.row != row;
}
