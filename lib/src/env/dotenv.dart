/// Reads `.env` files (`KEY=VALUE`, `#` comments, optional quotes and
/// `export `), as `--dart-define-from-file` accepts them (spec 044 §3.5).
Map<String, String> parseDotEnv(String text) {
  final result = <String, String>{};
  for (final raw in text.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('export ')) line = line.substring(7).trim();
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_.]*$').hasMatch(key)) continue;
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      final quote = value[0];
      value = value.substring(1, value.length - 1);
      if (quote == '"') {
        value = value.replaceAll(r'\n', '\n').replaceAll(r'\"', '"');
      }
    } else {
      final hash = value.indexOf(' #');
      if (hash >= 0) value = value.substring(0, hash).trim();
    }
    result[key] = value;
  }
  return result;
}
