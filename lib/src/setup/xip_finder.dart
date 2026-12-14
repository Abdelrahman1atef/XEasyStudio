import 'dart:io';

import 'package:path/path.dart' as p;
// (it needs their Apple account), but once they have it, Studio finds it in
// their Downloads folder and offers it with one click.

/// The user's Downloads folder: the one Windows has on record (it can be
/// moved), else `%USERPROFILE%\Downloads`; `~/Downloads` on Linux.
Future<String?> downloadsFolder({Map<String, String>? environment}) async {
  final env = environment ?? Platform.environment;
  if (!Platform.isWindows) {
    final home = env['HOME'];
    return home == null ? null : p.join(home, 'Downloads');
  }
  try {
    final result = await Process.run('reg', [
      'query',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders',
      '/v',
      '{374DE290-123F-4565-9164-39C4925E467B}',
    ]);
    final match = RegExp(
      r'REG_(?:EXPAND_)?SZ\s+(.+)$',
      multiLine: true,
    ).firstMatch('${result.stdout}');
    if (result.exitCode == 0 && match != null) {
      final raw = match.group(1)!.trim();
      final expanded = raw.replaceAllMapped(RegExp('%([^%]+)%'), (m) {
        final name = m.group(1)!.toUpperCase();
        for (final MapEntry(:key, :value) in env.entries) {
          if (key.toUpperCase() == name) return value;
        }
        return m.group(0)!;
      });
      if (Directory(expanded).existsSync()) return expanded;
    }
  } on Object {
    // Fall back below.
  }
  final profile = env['USERPROFILE'];
  return profile == null ? null : p.join(profile, 'Downloads');
}

/// `Xcode*.xip` files in [folder], newest first. Never throws.
List<File> xcodeXipsIn(String? folder) {
  if (folder == null) return const [];
  try {
    final dir = Directory(folder);
    if (!dir.existsSync()) return const [];
    final found = [
      for (final entity in dir.listSync(followLinks: false))
        if (entity is File &&
            RegExp(r'^xcode.*\.xip$', caseSensitive: false)
                .hasMatch(p.basename(entity.path)))
          entity,
    ];
    found.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return found;
  } on FileSystemException {
    return const [];
  }
}
