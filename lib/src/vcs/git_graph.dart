import 'git_models.dart';

/// One row of the commit graph in the Git log: the commit's column and the
/// lanes entering ([before]) and leaving ([after]) the row. A lane holds the
/// hash of the commit it leads to.
class GraphRow {
  const GraphRow(
    this.column,
    this.before,
    this.after,
    this.hash, [
    this.parents = const [],
  ]);
  final int column;
  final List<String?> before;
  final List<String?> after;
  final String hash;
  final List<String> parents;

  int get width {
    final a = before.length > after.length ? before.length : after.length;
    return a > column + 1 ? a : column + 1;
  }
}

/// Lays out [commits] (newest first, as `git log` prints them) in lanes.
/// Lanes keep their column while they pass through, so lines stay straight.
List<GraphRow> layoutGraph(List<GitCommit> commits) {
  var lanes = <String?>[];
  final rows = <GraphRow>[];
  for (final commit in commits) {
    var column = lanes.indexOf(commit.hash);
    if (column < 0) {
      column = lanes.indexOf(null);
      if (column < 0) {
        column = lanes.length;
        lanes.add(commit.hash);
      } else {
        lanes[column] = commit.hash;
      }
    }
    final before = List<String?>.of(lanes);
    final after = List<String?>.of(lanes);
    for (var i = 0; i < after.length; i++) {
      if (after[i] == commit.hash) after[i] = null;
    }
    for (var k = 0; k < commit.parents.length; k++) {
      final parent = commit.parents[k];
      if (after.contains(parent)) continue;
      if (k == 0) {
        after[column] = parent;
      } else {
        final free = after.indexOf(null);
        if (free < 0) {
          after.add(parent);
        } else {
          after[free] = parent;
        }
      }
    }
    while (after.isNotEmpty && after.last == null) {
      after.removeLast();
    }
    rows.add(GraphRow(column, before, after, commit.hash, commit.parents));
    lanes = after;
  }
  return rows;
}
