import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../workbench/tool_launcher.dart';
import 'git_models.dart';
import 'secret_files.dart';

/// The result of a git operation shown to the user.
class GitOutcome {
  const GitOutcome(this.ok, this.message);
  final bool ok;

  /// git's own text (errors are shown as git wrote them).
  final String message;
}

enum ResetMode { soft, mixed, hard }

/// Git for one project (spec 044 §3.7), through the git installed on this
/// PC. Sign-in for remotes is left to Git Credential Manager; Studio never
/// reads or stores git passwords (D5).
class GitService extends ChangeNotifier {
  GitService({
    required this.launcher,
    required this.root,
    required this._gitExecutable,
    this._environment,
  });

  final ToolLauncher launcher;

  /// The project folder (may sit inside a larger repository).
  final String root;
  final String? Function() _gitExecutable;
  final Map<String, String> Function()? _environment;

  /// The repository's top folder; `null` when the project is not in one.
  String? repoRoot;

  /// git was not found on this PC.
  bool gitMissing = false;
  GitStatus status = const GitStatus();
  List<GitBranch> branches = const [];

  /// The operation running now ("Pushing…"), or `null`.
  String? busy;

  /// The last operation's failure, shown until the next one.
  String? lastError;

  /// A merge, rebase, cherry-pick or revert is in progress.
  String? operationInProgress;

  bool get isRepo => repoRoot != null;
  bool _refreshing = false;
  bool _refreshAgain = false;
  Timer? _refreshTimer;
  final Map<String, GitFileStatus> _byPath = {};

  bool get _windows => Platform.isWindows;

  String _key(String path) {
    final normalized = p.normalize(path);
    return _windows ? normalized.toLowerCase() : normalized;
  }

  /// The status of [absolutePath], or `null` when unchanged.
  GitFileStatus? statusOf(String absolutePath) => _byPath[_key(absolutePath)];

  /// Whether a folder contains changed files (for tree colours).
  bool folderHasChanges(String absoluteFolder) {
    final prefix = _key(absoluteFolder) + p.separator;
    return _byPath.keys.any((k) => k.startsWith(prefix));
  }

  /// The absolute path of a repository-relative [path].
  String absolute(String path) => p.normalize(p.join(repoRoot ?? root, path));

  /// [absolutePath] relative to the repository root, with `/`.
  String relative(String absolutePath) =>
      p.relative(absolutePath, from: repoRoot ?? root).replaceAll('\\', '/');

  Future<ToolResult> _git(
    List<String> args, {
    List<int>? stdin,
    Duration timeout = const Duration(minutes: 2),
    String? workingDirectory,
  }) async {
    final git = _gitExecutable();
    if (git == null) {
      gitMissing = true;
      return const ToolResult(-1, '', 'git was not found on this PC.');
    }
    gitMissing = false;
    return launcher.run(
      git,
      ['-c', 'core.quotepath=off', '-c', 'color.ui=never', ...args],
      workingDirectory: workingDirectory ?? repoRoot ?? root,
      environment: {
        ...(_environment?.call() ?? Platform.environment),
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_EDITOR': 'true',
        'GIT_SEQUENCE_EDITOR': 'true',
        'GIT_PAGER': 'cat',
        'GIT_OPTIONAL_LOCKS': '0',
      },
      stdin: stdin,
      timeout: timeout,
    );
  }

  /// Refreshes soon (coalesces bursts of file events).
  void scheduleRefresh([Duration delay = const Duration(milliseconds: 400)]) {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(delay, refresh);
  }

  /// Reads the repository root, status and branches.
  Future<void> refresh() async {
    if (_refreshing) {
      _refreshAgain = true;
      return;
    }
    _refreshing = true;
    try {
      if (repoRoot == null) {
        final top = await _git([
          'rev-parse',
          '--show-toplevel',
        ], workingDirectory: root);
        if (!top.ok) {
          repoRoot = null;
          status = const GitStatus();
          branches = const [];
          _byPath.clear();
          notifyListeners();
          return;
        }
        repoRoot = p.normalize(top.stdout.trim());
      }
      final result = await _git([
        'status',
        '--porcelain=v2',
        '--branch',
        '--show-stash',
        '--untracked-files=all',
        '-z',
      ]);
      if (!result.ok) {
        // The repository went away (folder deleted, .git removed).
        repoRoot = null;
        status = const GitStatus();
        _byPath.clear();
        notifyListeners();
        return;
      }
      status = parseStatus(result.stdout);
      _byPath
        ..clear()
        ..addEntries([
          for (final f in status.files) MapEntry(_key(absolute(f.path)), f),
        ]);
      final refs = await _git([
        'for-each-ref',
        '--format=$branchFormat',
        '--sort=-committerdate',
        'refs/heads',
        'refs/remotes',
        'refs/tags',
      ]);
      branches = refs.ok ? parseBranches(refs.stdout) : const [];
      operationInProgress = await _readOperation();
      notifyListeners();
    } finally {
      _refreshing = false;
      if (_refreshAgain) {
        _refreshAgain = false;
        scheduleRefresh(const Duration(milliseconds: 50));
      }
    }
  }

  Future<String?> _readOperation() async {
    final gitDir = await _git(['rev-parse', '--git-dir']);
    if (!gitDir.ok) return null;
    var dir = gitDir.stdout.trim();
    if (!p.isAbsolute(dir)) dir = p.join(repoRoot ?? root, dir);
    bool has(String name) =>
        FileSystemEntity.typeSync(p.join(dir, name)) !=
        FileSystemEntityType.notFound;
    if (has('rebase-merge') || has('rebase-apply')) return 'rebase';
    if (has('MERGE_HEAD')) return 'merge';
    if (has('CHERRY_PICK_HEAD')) return 'cherry-pick';
    if (has('REVERT_HEAD')) return 'revert';
    return null;
  }

  /// Runs an operation that changes the repository: shows [label] while it
  /// runs, records a failure in [lastError], then refreshes.
  Future<GitOutcome> _operation(
    String label,
    List<String> args, {
    List<int>? stdin,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    busy = label;
    lastError = null;
    notifyListeners();
    final started = DateTime.now();
    try {
      final result = await _git(args, stdin: stdin, timeout: timeout);
      final message = result.message;
      if (!result.ok) lastError = message.isEmpty ? '$label failed.' : message;
      _log(
        GitConsoleEntry(
          time: started,
          command: 'git ${args.join(' ')}',
          exitCode: result.exitCode,
          duration: DateTime.now().difference(started),
          output: [
            result.stdout.trim(),
            result.stderr.trim(),
          ].where((t) => t.isNotEmpty).join('\n'),
        ),
      );
      return GitOutcome(result.ok, message);
    } finally {
      busy = null;
      await refresh();
    }
  }

  /// The commands the IDE ran for you and their output, newest last (the
  /// Git tool window's Console tab, as in Android Studio).
  final List<GitConsoleEntry> console = [];

  void _log(GitConsoleEntry entry) {
    console.add(entry);
    if (console.length > 300) console.removeAt(0);
  }

  // ------------------------------------------------------------- setup

  Future<GitOutcome> init() async {
    final result = await _git(['init'], workingDirectory: root);
    repoRoot = null;
    await refresh();
    return GitOutcome(result.ok, result.message);
  }

  /// Clones [url] into [parent]/[folderName]; returns the new folder.
  Future<({GitOutcome outcome, String path})> clone(
    String url,
    String parent,
    String folderName,
  ) async {
    final target = p.join(parent, folderName);
    final result = await _git(
      ['clone', '--progress', url, target],
      workingDirectory: parent,
      timeout: const Duration(minutes: 30),
    );
    return (outcome: GitOutcome(result.ok, result.message), path: target);
  }

  // ---------------------------------------------------------- changes

  Future<GitOutcome> stage(List<String> absolutePaths) => _operation(
    'Staging',
    ['add', '--', for (final path in absolutePaths) relative(path)],
  );

  Future<GitOutcome> unstage(List<String> absolutePaths) =>
      _operation('Unstaging', [
        if (status.initial) ...[
          'rm',
          '--cached',
          '-r',
          '-q',
        ] else ...[
          'reset',
          '-q',
          'HEAD',
        ],
        '--',
        for (final path in absolutePaths) relative(path),
      ]);

  /// Discards work-tree changes: tracked files go back to HEAD (index
  /// included), untracked files are deleted. The caller confirms first.
  Future<GitOutcome> discard(List<String> absolutePaths) async {
    final tracked = <String>[];
    final untracked = <String>[];
    for (final path in absolutePaths) {
      final s = statusOf(path);
      (s != null && s.untracked ? untracked : tracked).add(relative(path));
    }
    var outcome = const GitOutcome(true, '');
    if (tracked.isNotEmpty && !status.initial) {
      outcome = await _operation('Rolling back', [
        'checkout',
        'HEAD',
        '--',
        ...tracked,
      ]);
    }
    if (outcome.ok && untracked.isNotEmpty) {
      outcome = await _operation('Removing new files', [
        'clean',
        '-f',
        '-q',
        '--',
        ...untracked,
      ]);
    }
    return outcome;
  }

  /// Files about to be committed that look like signing secrets.
  List<({String path, String reason})> secretsAmong(
    List<String> absolutePaths,
  ) => [
    for (final path in absolutePaths)
      if (secretReason(path) case final reason?) (path: path, reason: reason),
  ];

  /// Commits [absolutePaths] (all staged files when empty) with [message].
  Future<GitOutcome> commit(
    String message, {
    List<String> absolutePaths = const [],
    bool amend = false,
  }) async {
    if (absolutePaths.isNotEmpty) {
      final added = await _git([
        'add',
        '--',
        for (final f in absolutePaths) relative(f),
      ]);
      if (!added.ok) {
        lastError = added.message;
        notifyListeners();
        return GitOutcome(false, added.message);
      }
    }
    return _operation('Committing', [
      'commit',
      if (amend) '--amend',
      '--file=-',
      if (absolutePaths.isNotEmpty) ...[
        '--',
        for (final f in absolutePaths) relative(f),
      ],
    ], stdin: utf8.encode(message));
  }

  /// The last commit's message (for amend).
  Future<String> lastCommitMessage() async {
    final result = await _git(['log', '-1', '--format=%B']);
    return result.ok ? result.stdout.trimRight() : '';
  }

  // --------------------------------------------------------- branches

  GitBranch? get currentBranch => branches.where((b) => b.current).firstOrNull;

  Future<GitOutcome> checkout(String name) =>
      _operation('Checking out $name', ['checkout', name]);

  /// Checks out remote branch [remote] as a new local tracking branch.
  Future<GitOutcome> checkoutRemote(GitBranch remote) => _operation(
    'Checking out ${remote.localName}',
    ['checkout', '--track', remote.name],
  );

  Future<GitOutcome> createBranch(
    String name, {
    String? startPoint,
    bool checkout = true,
  }) => _operation('Creating $name', [
    if (checkout) ...['checkout', '-b', name] else ...['branch', name],
    ?startPoint,
  ]);

  Future<GitOutcome> renameBranch(String from, String to) =>
      _operation('Renaming $from', ['branch', '-m', from, to]);

  Future<GitOutcome> deleteBranch(String name, {bool force = false}) =>
      _operation('Deleting $name', ['branch', force ? '-D' : '-d', name]);

  Future<GitOutcome> deleteRemoteBranch(GitBranch remote) {
    final slash = remote.name.indexOf('/');
    return _operation('Deleting ${remote.name}', [
      'push',
      remote.name.substring(0, slash),
      '--delete',
      remote.name.substring(slash + 1),
    ], timeout: const Duration(minutes: 10));
  }

  Future<GitOutcome> merge(String name) =>
      _operation('Merging $name', ['merge', '--no-edit', name]);

  Future<GitOutcome> rebase(String onto) =>
      _operation('Rebasing onto $onto', ['rebase', onto]);

  Future<GitOutcome> abortOperation() {
    final op = operationInProgress ?? 'merge';
    return _operation('Aborting $op', [op, '--abort']);
  }

  Future<GitOutcome> continueOperation() {
    final op = operationInProgress ?? 'merge';
    return op == 'merge'
        ? _operation('Committing the merge', ['commit', '--no-edit'])
        : _operation('Continuing $op', [op, '--continue']);
  }

  Future<GitOutcome> tag(String name, {String? commit}) =>
      _operation('Tagging $name', ['tag', name, ?commit]);

  // ----------------------------------------------------------- remotes

  Future<List<String>> remotes() async {
    final result = await _git(['remote']);
    return result.ok
        ? result.stdout
              .split('\n')
              .map((r) => r.trim())
              .where((r) => r.isNotEmpty)
              .toList()
        : const [];
  }

  Future<GitOutcome> fetch() => _operation('Fetching', [
    'fetch',
    '--all',
    '--prune',
  ], timeout: const Duration(minutes: 10));

  /// "Update project": fetch and pull, by merge or rebase.
  Future<GitOutcome> pull({bool rebase = false}) => _operation('Updating', [
    'pull',
    rebase ? '--rebase' : '--no-rebase',
    '--no-edit',
  ], timeout: const Duration(minutes: 10));

  /// Pushes the current branch; sets its upstream when it has none. Force
  /// pushes only "with lease" (spec 044 §3.7).
  Future<GitOutcome> push({bool force = false, String remote = 'origin'}) {
    final branch = status.branch;
    final needsUpstream = status.upstream == null && branch != null;
    return _operation('Pushing', [
      'push',
      if (force) '--force-with-lease',
      if (needsUpstream) ...['--set-upstream', remote, branch],
    ], timeout: const Duration(minutes: 10));
  }

  /// Commits that a push would send (`@{u}..HEAD`, or all local ones).
  Future<List<GitCommit>> outgoingCommits() async {
    final range = status.upstream == null ? 'HEAD' : '@{u}..HEAD';
    final args = [
      'log',
      '--format=$logFormat',
      '-n',
      '200',
      range,
      if (status.upstream == null) ...['--not', '--remotes'],
    ];
    final result = await _git(args);
    return result.ok ? parseLog(result.stdout) : const [];
  }

  // ------------------------------------------------------------- stash

  Future<List<GitStash>> stashes() async {
    final result = await _git(['stash', 'list', '--format=$stashFormat']);
    return result.ok ? parseStashes(result.stdout) : const [];
  }

  Future<GitOutcome> stash(String message, {bool includeUntracked = true}) =>
      _operation('Stashing', [
        'stash',
        'push',
        if (includeUntracked) '--include-untracked',
        if (message.trim().isNotEmpty) ...['-m', message.trim()],
      ]);

  Future<GitOutcome> stashPop(String ref) =>
      _operation('Unstashing', ['stash', 'pop', ref]);
  Future<GitOutcome> stashApply(String ref) =>
      _operation('Applying stash', ['stash', 'apply', ref]);
  Future<GitOutcome> stashDrop(String ref) =>
      _operation('Dropping stash', ['stash', 'drop', ref]);

  // --------------------------------------------------------------- log

  /// Commits for the Git log, newest first.
  Future<List<GitCommit>> log({
    String? branch,
    String? author,
    String? text,
    String? path,
    DateTime? since,
    int skip = 0,
    int limit = 300,
  }) async {
    final result = await _git([
      'log',
      '--format=$logFormat',
      '--topo-order',
      '-n',
      '$limit',
      if (skip > 0) '--skip=$skip',
      if (author != null && author.isNotEmpty) '--author=$author',
      if (text != null && text.isNotEmpty) ...['--grep=$text', '-i'],
      if (since != null) '--since=${since.toIso8601String()}',
      if (branch == null || branch.isEmpty) '--all' else branch,
      if (path != null && path.isNotEmpty) ...['--', relative(path)],
    ], timeout: const Duration(minutes: 1));
    return result.ok ? parseLog(result.stdout) : const [];
  }

  Future<String> commitMessage(String hash) async {
    final result = await _git(['show', '-s', '--format=%B', hash]);
    return result.ok ? result.stdout.trimRight() : '';
  }

  Future<List<GitChangedFile>> changedFiles(String hash) async {
    final result = await _git([
      'show',
      '--format=',
      '--name-status',
      '-M',
      '-z',
      '--first-parent',
      hash,
    ]);
    return result.ok ? parseNameStatusZ(result.stdout) : const [];
  }

  /// A file's text at [revision] (`HEAD`, a hash, or `:` for the index);
  /// `null` when it did not exist there.
  Future<String?> fileAt(String revision, String absolutePath) async {
    final spec = revision == ':'
        ? ':${relative(absolutePath)}'
        : '$revision:${relative(absolutePath)}';
    final result = await _git(['show', spec]);
    if (!result.ok) return null;
    return result.stdout.replaceAll('\r\n', '\n');
  }

  /// Blame for [absolutePath]; [contents] blames unsaved editor text.
  Future<List<BlameLine>> blame(String absolutePath, {String? contents}) async {
    final result = await _git([
      'blame',
      '--porcelain',
      if (contents != null) ...['--contents', '-'],
      '--',
      relative(absolutePath),
    ], stdin: contents == null ? null : utf8.encode(contents));
    return result.ok ? parseBlame(result.stdout) : const [];
  }

  Future<GitOutcome> cherryPick(String hash) =>
      _operation('Cherry-picking', ['cherry-pick', hash]);

  Future<GitOutcome> revertCommit(String hash) =>
      _operation('Reverting', ['revert', '--no-edit', hash]);

  Future<GitOutcome> reset(String hash, ResetMode mode) =>
      _operation('Resetting', ['reset', '--${mode.name}', hash]);

  /// Marks conflicted [absolutePaths] as resolved.
  Future<GitOutcome> markResolved(List<String> absolutePaths) => _operation(
    'Marking resolved',
    ['add', '--', for (final f in absolutePaths) relative(f)],
  );

  /// Resolves a conflicted file by taking one side entirely ("Accept
  /// yours" / "Accept theirs" in Android Studio's conflicts dialog).
  Future<GitOutcome> acceptSide(
    String absolutePath, {
    required bool ours,
  }) async {
    final path = relative(absolutePath);
    final taken = await _operation(
      ours ? 'Accepting yours' : 'Accepting theirs',
      ['checkout', ours ? '--ours' : '--theirs', '--', path],
    );
    if (!taken.ok) return taken;
    return _operation('Marking resolved', ['add', '--', path]);
  }

  /// Adds [pattern] to the repository's `.gitignore`.
  Future<void> addToGitignore(String pattern) async {
    final file = File(p.join(repoRoot ?? root, '.gitignore'));
    final existing = await file.exists() ? await file.readAsString() : '';
    if (existing.split('\n').map((l) => l.trim()).contains(pattern)) return;
    final prefix = existing.isEmpty || existing.endsWith('\n') ? '' : '\n';
    await file.writeAsString('$existing$prefix$pattern\n');
    await refresh();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    super.dispose();
  }
}

/// One command in the Git console.
class GitConsoleEntry {
  const GitConsoleEntry({
    required this.time,
    required this.command,
    required this.exitCode,
    required this.duration,
    required this.output,
  });

  final DateTime time;
  final String command;
  final int exitCode;
  final Duration duration;
  final String output;

  bool get ok => exitCode == 0;
}
