/// Git data as typed values, and parsers for git's machine-readable output
/// (`status --porcelain=v2 -z`, `for-each-ref`, `log --format`, unified
/// diffs, `blame --porcelain`). Pure functions, tested without git.
library;

/// How a file shows in the tree and tabs (spec 044 §3.7 "Colours").
enum GitFileState {
  modified,
  added,
  deleted,
  renamed,
  untracked,
  ignored,
  conflicted,
}

/// One changed file from `git status`.
class GitFileStatus {
  const GitFileStatus({
    required this.path,
    required this.index,
    required this.worktree,
    this.origPath,
    this.conflict = false,
    this.untracked = false,
    this.ignored = false,
  });

  /// Path relative to the repository root, with `/`.
  final String path;
  final String? origPath;

  /// git's X (index) and Y (work tree) letters; `.` means unchanged.
  final String index;
  final String worktree;
  final bool conflict;
  final bool untracked;
  final bool ignored;

  bool get staged => !untracked && !ignored && !conflict && index != '.';
  bool get unstaged => untracked || conflict || worktree != '.';

  GitFileState get state {
    if (conflict) return GitFileState.conflicted;
    if (untracked) return GitFileState.untracked;
    if (ignored) return GitFileState.ignored;
    if (index == 'A' && worktree != 'D') return GitFileState.added;
    if (index == 'D' || worktree == 'D') return GitFileState.deleted;
    if (index == 'R' || index == 'C') return GitFileState.renamed;
    return GitFileState.modified;
  }

  /// A one-letter badge: M, A, D, R, U (untracked), C (conflict).
  String get letter => switch (state) {
    GitFileState.modified => 'M',
    GitFileState.added => 'A',
    GitFileState.deleted => 'D',
    GitFileState.renamed => 'R',
    GitFileState.untracked => 'U',
    GitFileState.ignored => 'I',
    GitFileState.conflicted => 'C',
  };
}

class GitStatus {
  const GitStatus({
    this.branch,
    this.oid,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.stashCount = 0,
    this.files = const [],
  });

  /// The current branch; `null` when HEAD is detached.
  final String? branch;

  /// The HEAD commit; `null` before the first commit.
  final String? oid;
  final String? upstream;
  final int ahead;
  final int behind;
  final int stashCount;
  final List<GitFileStatus> files;

  bool get detached => branch == null && oid != null;
  bool get initial => oid == null;
  bool get hasConflicts => files.any((f) => f.conflict);

  List<GitFileStatus> get changes =>
      files.where((f) => !f.ignored).toList(growable: false);
}

/// Parses `git status --porcelain=v2 --branch --show-stash -z`.
GitStatus parseStatus(String output) {
  String? branch, oid, upstream;
  var ahead = 0, behind = 0, stash = 0;
  final files = <GitFileStatus>[];
  final tokens = output.split('\x00');
  for (var i = 0; i < tokens.length; i++) {
    final entry = tokens[i];
    if (entry.isEmpty) continue;
    if (entry.startsWith('# ')) {
      final parts = entry.substring(2).split(' ');
      switch (parts.first) {
        case 'branch.oid':
          oid = parts.length > 1 && parts[1] != '(initial)' ? parts[1] : null;
        case 'branch.head':
          branch = parts.length > 1 && parts[1] != '(detached)'
              ? parts.sublist(1).join(' ')
              : null;
        case 'branch.upstream':
          upstream = parts.length > 1 ? parts.sublist(1).join(' ') : null;
        case 'branch.ab':
          if (parts.length >= 3) {
            ahead = int.tryParse(parts[1].replaceAll('+', '')) ?? 0;
            behind = int.tryParse(parts[2].replaceAll('-', '')) ?? 0;
          }
        case 'stash':
          stash = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
      }
      continue;
    }
    switch (entry[0]) {
      case '1':
        final f = _splitFields(entry, 9);
        if (f == null) continue;
        files.add(GitFileStatus(path: f[8], index: f[1][0], worktree: f[1][1]));
      case '2':
        final f = _splitFields(entry, 10);
        if (f == null) continue;
        final orig = i + 1 < tokens.length ? tokens[++i] : null;
        files.add(
          GitFileStatus(
            path: f[9],
            origPath: orig,
            index: f[1][0],
            worktree: f[1][1],
          ),
        );
      case 'u':
        final f = _splitFields(entry, 11);
        if (f == null) continue;
        files.add(
          GitFileStatus(
            path: f[10],
            index: f[1][0],
            worktree: f[1][1],
            conflict: true,
          ),
        );
      case '?':
        files.add(
          GitFileStatus(
            path: entry.substring(2),
            index: '?',
            worktree: '?',
            untracked: true,
          ),
        );
      case '!':
        files.add(
          GitFileStatus(
            path: entry.substring(2),
            index: '!',
            worktree: '!',
            ignored: true,
          ),
        );
    }
  }
  return GitStatus(
    branch: branch,
    oid: oid,
    upstream: upstream,
    ahead: ahead,
    behind: behind,
    stashCount: stash,
    files: files,
  );
}

/// [entry] split on spaces into [count] fields; the last keeps its spaces.
List<String>? _splitFields(String entry, int count) {
  final fields = <String>[];
  var start = 0;
  for (var n = 0; n < count - 1; n++) {
    final space = entry.indexOf(' ', start);
    if (space < 0) return null;
    fields.add(entry.substring(start, space));
    start = space + 1;
  }
  fields.add(entry.substring(start));
  return fields[1].length == 2 ? fields : null;
}

class GitBranch {
  const GitBranch({
    required this.name,
    required this.ref,
    required this.hash,
    this.upstream,
    this.track = '',
    this.current = false,
    this.time,
    this.subject = '',
  });

  /// Short name: `main`, `origin/main`, `v1.0`.
  final String name;

  /// Full ref: `refs/heads/main`.
  final String ref;
  final String hash;
  final String? upstream;

  /// `[ahead 1, behind 2]`, `[gone]` or empty.
  final String track;
  final bool current;
  final DateTime? time;
  final String subject;

  bool get isLocal => ref.startsWith('refs/heads/');
  bool get isRemote => ref.startsWith('refs/remotes/');
  bool get isTag => ref.startsWith('refs/tags/');

  /// For a remote branch: the name without the remote (`origin/x` → `x`).
  String get localName {
    if (!isRemote) return name;
    final slash = name.indexOf('/');
    return slash < 0 ? name : name.substring(slash + 1);
  }
}

/// The `for-each-ref` format [parseBranches] reads.
const branchFormat =
    '%(refname)%00%(refname:short)%00%(objectname:short)%00'
    '%(upstream:short)%00%(upstream:track)%00%(HEAD)%00'
    '%(committerdate:unix)%00%(subject)';

List<GitBranch> parseBranches(String output) {
  final branches = <GitBranch>[];
  for (final line in output.split('\n')) {
    if (line.trim().isEmpty) continue;
    final f = line.split('\x00');
    if (f.length < 8) continue;
    if (f[0].endsWith('/HEAD')) continue;
    final seconds = int.tryParse(f[6]);
    branches.add(
      GitBranch(
        ref: f[0],
        name: f[1],
        hash: f[2],
        upstream: f[3].isEmpty ? null : f[3],
        track: f[4],
        current: f[5] == '*',
        time: seconds == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
        subject: f.sublist(7).join('\x00'),
      ),
    );
  }
  return branches;
}

class GitCommit {
  const GitCommit({
    required this.hash,
    required this.parents,
    required this.author,
    required this.email,
    required this.time,
    required this.refs,
    required this.subject,
  });

  final String hash;
  final List<String> parents;
  final String author;
  final String email;
  final DateTime time;

  /// Decorations: `HEAD -> main`, `origin/main`, `tag: v1`.
  final List<String> refs;
  final String subject;

  String get shortHash => hash.length > 8 ? hash.substring(0, 8) : hash;
  bool get isMerge => parents.length > 1;
}

/// The `log --format` [parseLog] reads (fields split by 0x1F, records 0x1E).
const logFormat = '%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1e';

List<GitCommit> parseLog(String output) {
  final commits = <GitCommit>[];
  for (final record in output.split('\x1e')) {
    final text = record.trim();
    if (text.isEmpty) continue;
    final f = text.split('\x1f');
    if (f.length < 7) continue;
    final seconds = int.tryParse(f[4]) ?? 0;
    commits.add(
      GitCommit(
        hash: f[0],
        parents: f[1].trim().isEmpty ? const [] : f[1].trim().split(' '),
        author: f[2],
        email: f[3],
        time: DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
        refs: f[5].trim().isEmpty
            ? const []
            : f[5].split(',').map((r) => r.trim()).toList(),
        subject: f.sublist(6).join('\x1f'),
      ),
    );
  }
  return commits;
}

/// A file a commit changed (`--name-status`).
class GitChangedFile {
  const GitChangedFile(this.status, this.path, [this.origPath]);
  final String status;
  final String path;
  final String? origPath;
}

/// Parses `git show --name-status --format= -z` style output (records split
/// by NUL: status, path[, new path]).
List<GitChangedFile> parseNameStatusZ(String output) {
  final tokens = output.split('\x00').where((t) => t.isNotEmpty).toList();
  final files = <GitChangedFile>[];
  for (var i = 0; i < tokens.length; i++) {
    final status = tokens[i].trim();
    if (status.isEmpty) continue;
    final letter = status[0];
    if ((letter == 'R' || letter == 'C') && i + 2 < tokens.length) {
      files.add(GitChangedFile(letter, tokens[i + 2], tokens[i + 1]));
      i += 2;
    } else if (i + 1 < tokens.length) {
      files.add(GitChangedFile(letter, tokens[i + 1]));
      i += 1;
    }
  }
  return files;
}

class GitStash {
  const GitStash(this.ref, this.message, this.time);
  final String ref;
  final String message;
  final DateTime time;
}

/// The `stash list --format` [parseStashes] reads.
const stashFormat = '%gd%x1f%gs%x1f%ct';

List<GitStash> parseStashes(String output) => [
  for (final line in output.split('\n'))
    if (line.split('\x1f') case [final ref, final message, final time])
      GitStash(
        ref,
        message,
        DateTime.fromMillisecondsSinceEpoch((int.tryParse(time) ?? 0) * 1000),
      ),
];

/// One line of `git blame`.
class BlameLine {
  const BlameLine({
    required this.hash,
    required this.author,
    required this.time,
    required this.summary,
  });

  final String hash;
  final String author;
  final DateTime time;
  final String summary;

  /// Lines not committed yet blame to the all-zero hash.
  bool get uncommitted => hash.startsWith('0000000');
  String get shortHash => hash.length > 8 ? hash.substring(0, 8) : hash;
}

/// Parses `git blame --porcelain` into one entry per final line.
List<BlameLine> parseBlame(String output) {
  final byHash = <String, Map<String, String>>{};
  final result = <BlameLine>[];
  String? current;
  final header = RegExp(r'^([0-9a-f]{40}) (\d+) (\d+)(?: (\d+))?$');
  for (final line in output.split('\n')) {
    if (line.startsWith('\t')) {
      final hash = current;
      if (hash == null) continue;
      final info = byHash[hash] ?? const {};
      final seconds = int.tryParse(info['author-time'] ?? '') ?? 0;
      result.add(
        BlameLine(
          hash: hash,
          author: info['author'] ?? '',
          time: DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
          summary: info['summary'] ?? '',
        ),
      );
      continue;
    }
    final match = header.firstMatch(line);
    if (match != null) {
      current = match[1];
      byHash.putIfAbsent(current!, () => {});
      continue;
    }
    final space = line.indexOf(' ');
    if (current != null && space > 0) {
      byHash[current]![line.substring(0, space)] = line.substring(space + 1);
    }
  }
  return result;
}
