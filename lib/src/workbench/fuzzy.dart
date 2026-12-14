/// Fuzzy matching for Search Everywhere and Go to file (spec 044 §3.3).
///
/// Every query character must appear in order. Matches score higher at the
/// start, after a separator (`/`, `_`, `-`, `.`, space), on an upper-case
/// letter in camelCase, and when consecutive. `null` means no match.
library;

class FuzzyMatch {
  const FuzzyMatch(this.score, this.positions);

  final int score;

  /// Indexes of the matched characters in the candidate.
  final List<int> positions;
}

FuzzyMatch? fuzzyMatch(String query, String candidate) {
  final q = query.replaceAll(' ', '');
  if (q.isEmpty) return const FuzzyMatch(0, []);
  if (q.length > candidate.length) return null;
  final lowerQ = q.toLowerCase();
  final lowerC = candidate.toLowerCase();
  final positions = <int>[];
  var score = 0;
  var ci = 0;
  var previous = -2;
  for (var qi = 0; qi < lowerQ.length; qi++) {
    final ch = lowerQ.codeUnitAt(qi);
    // Prefer a word-start match ahead over the first plain occurrence.
    var found = -1;
    var firstPlain = -1;
    for (var i = ci; i < lowerC.length; i++) {
      if (lowerC.codeUnitAt(i) != ch) continue;
      if (firstPlain < 0) firstPlain = i;
      if (i == previous + 1 || _isWordStart(candidate, i)) {
        found = i;
        break;
      }
    }
    if (found < 0) found = firstPlain;
    if (found < 0) return null;
    var bonus = 1;
    if (found == 0) bonus += 8;
    if (_isWordStart(candidate, found)) bonus += 6;
    if (found == previous + 1) bonus += 5;
    if (candidate.codeUnitAt(found) == q.codeUnitAt(qi)) bonus += 1;
    score += bonus;
    positions.add(found);
    previous = found;
    ci = found + 1;
  }
  // Shorter candidates and matches in the last path segment rank first.
  final slash = candidate.lastIndexOf(RegExp(r'[\\/]'));
  if (positions.first > slash) score += 10;
  score -= candidate.length ~/ 8;
  return FuzzyMatch(score, positions);
}

bool _isWordStart(String text, int index) {
  if (index == 0) return true;
  final previous = text[index - 1];
  if ('/\\_-. '.contains(previous)) return true;
  final ch = text[index];
  final isUpper = ch.toUpperCase() == ch && ch.toLowerCase() != ch;
  final prevLower =
      previous.toLowerCase() == previous && previous.toUpperCase() != previous;
  return isUpper && prevLower;
}

/// Ranks [items] by how well [label] matches [query], best first.
List<T> fuzzyRank<T>(
  String query,
  Iterable<T> items,
  String Function(T item) label, {
  int limit = 50,
}) {
  final scored = <(T, int)>[];
  for (final item in items) {
    final match = fuzzyMatch(query, label(item));
    if (match != null) scored.add((item, match.score));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (item, _) in scored.take(limit)) item];
}
