import 'package:path/path.dart' as p;

/// Files that look like signing secrets: Studio warns before they are
/// committed and offers to ignore them (spec 044 §3.7).
///
/// Returns why [path] looks secret, or `null`.
String? secretReason(String path) {
  final name = p.posix.basename(path.replaceAll('\\', '/'));
  final lower = name.toLowerCase();
  final ext = p.posix.extension(lower);
  if (ext == '.p8') {
    return lower.startsWith('authkey_')
        ? 'an App Store Connect API key'
        : 'a private key (.p8)';
  }
  if (ext == '.p12' || ext == '.pfx') {
    return 'a signing certificate with its private key';
  }
  if (ext == '.mobileprovision') return 'a provisioning profile';
  if (ext == '.jks' || ext == '.keystore') return 'an Android keystore';
  if (ext == '.pem' || ext == '.key') return 'a private key';
  if (lower == 'key.properties') return 'Android signing passwords';
  if (lower == '.env' ||
      (lower.startsWith('.env.') &&
          !const {
            '.env.example',
            '.env.sample',
            '.env.template',
          }.contains(lower))) {
    return 'environment secrets';
  }
  return null;
}

/// The `.gitignore` line that ignores [path] by its name pattern.
String ignorePatternFor(String path) {
  final name = p.posix.basename(path.replaceAll('\\', '/'));
  final ext = p.posix.extension(name);
  if (const {
    '.p8',
    '.p12',
    '.pfx',
    '.mobileprovision',
    '.jks',
    '.keystore',
    '.pem',
    '.key',
  }.contains(ext.toLowerCase())) {
    return '*$ext';
  }
  return name;
}

/// The usual `.gitignore` for a Flutter app (offered when there is none).
const flutterGitignore = '''
# Miscellaneous
*.class
*.log
*.pyc
*.swp
.DS_Store
.atom/
.build/
.buildlog/
.history
.svn/
.swiftpm/
migrate_working_dir/

# IntelliJ related
*.iml
*.ipr
*.iws
.idea/

# Flutter/Dart/Pub related
**/doc/api/
**/ios/Flutter/.last_build_id
.dart_tool/
.flutter-plugins-dependencies
.pub-cache/
.pub/
/build/
/coverage/

# Symbolication and obfuscation
app.*.symbols
app.*.map.json

# Android Studio will place build artifacts here
/android/app/debug
/android/app/profile
/android/app/release

# Signing secrets
*.p8
*.p12
*.mobileprovision
*.jks
*.keystore
key.properties
.env
''';
