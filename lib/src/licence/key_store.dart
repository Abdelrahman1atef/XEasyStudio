import 'dart:convert';
import 'dart:io';

/// Runs a program with [stdin] piped in and returns its exit code and output.
/// Secrets go through stdin, never through arguments (visible to other users).
typedef KeyStoreProcess = Future<({int exitCode, String stdout})> Function(
  String executable,
  List<String> arguments, {
  String? stdin,
});
abstract interface class LicenceKeyStore {
  /// The key survives a restart (OS protected storage).
  bool get persistent;

  Future<String?> read();

  /// Returns false when the key could not be kept.
  Future<bool> write(String key);

  Future<void> delete();
}

/// The key for this session only: no protected storage here, or a test.
class MemoryKeyStore implements LicenceKeyStore {
  MemoryKeyStore([this._key]);

  String? _key;

  @override
  bool get persistent => false;

  @override
  Future<String?> read() async => _key;

  @override
  Future<bool> write(String key) async {
    _key = key;
    return true;
  }

  @override
  Future<void> delete() async => _key = null;
}

/// Windows: DPAPI for the current user, through Windows PowerShell 5.1, which
/// ships with every Windows 10 and 11. Only the encrypted bytes reach disk.
class WindowsDpapiKeyStore implements LicenceKeyStore {
  WindowsDpapiKeyStore(this.file, {KeyStoreProcess? run})
    : _run = run ?? runKeyStoreProcess;

  final File file;
  final KeyStoreProcess _run;

  @override
  bool get persistent => true;

  static const _prelude =
      r"$ErrorActionPreference='Stop';"
      r'Add-Type -AssemblyName System.Security;'
      r"$entropy=[Text.Encoding]::UTF8.GetBytes('studio-licence-v1');"
      r'$scope=[Security.Cryptography.DataProtectionScope]::CurrentUser;'
      r'$in=[Console]::In.ReadToEnd().Trim();';

  static const protectScript =
      '$_prelude'
      r'$bytes=[Text.Encoding]::UTF8.GetBytes($in);'
      r'[Console]::Out.Write([Convert]::ToBase64String('
      r'[Security.Cryptography.ProtectedData]::Protect($bytes,$entropy,$scope)))';

  static const unprotectScript =
      '$_prelude'
      r'$bytes=[Security.Cryptography.ProtectedData]::Unprotect('
      r'[Convert]::FromBase64String($in),$entropy,$scope);'
      r'[Console]::Out.Write([Text.Encoding]::UTF8.GetString($bytes))';

  static List<String> _args(String script) => [
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'Bypass',
    '-Command',
    script,
  ];

  @override
  Future<String?> read() async {
    try {
      if (!await file.exists()) return null;
      final sealed = (await file.readAsString()).trim();
      if (sealed.isEmpty) return null;
      final result = await _run(
        'powershell.exe',
        _args(unprotectScript),
        stdin: sealed,
      );
      if (result.exitCode != 0 || result.stdout.isEmpty) return null;
      return result.stdout;
    } on Object {
      return null;
    }
  }

  @override
  Future<bool> write(String key) async {
    try {
      final result = await _run(
        'powershell.exe',
        _args(protectScript),
        stdin: key,
      );
      final sealed = result.stdout.trim();
      if (result.exitCode != 0 || sealed.isEmpty || sealed.contains(key)) {
        return false;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(sealed);
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> delete() async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Nothing left to protect if it cannot be read either.
    }
  }
}

/// Linux: the Secret Service (GNOME Keyring, KWallet) through `secret-tool`.
class SecretToolKeyStore implements LicenceKeyStore {
  SecretToolKeyStore({
    required this.service,
    this.account = 'licence',
    this.label = 'Studio licence key',
    KeyStoreProcess? run,
  }) : _run = run ?? runKeyStoreProcess;

  /// The attribute that names this app's entry.
  final String service;

  /// A second entry in the same keyring (the sign-in session), by account.
  final String account;
  final String label;
  final KeyStoreProcess _run;

  @override
  bool get persistent => true;

  List<String> get _attributes => ['service', service, 'account', account];

  @override
  Future<String?> read() async {
    try {
      final result = await _run('secret-tool', ['lookup', ..._attributes]);
      final key = result.stdout.trim();
      return result.exitCode == 0 && key.isNotEmpty ? key : null;
    } on Object {
      return null;
    }
  }

  @override
  Future<bool> write(String key) async {
    try {
      final result = await _run('secret-tool', [
        'store',
        '--label=$label',
        ..._attributes,
      ], stdin: key);
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> delete() async {
    try {
      await _run('secret-tool', ['clear', ..._attributes]);
    } on Object {
      // Not stored, or no Secret Service: nothing to clear.
    }
  }
}

/// [KeyStoreProcess] over `dart:io`, with a timeout so a locked keyring
/// prompt cannot hang Studio.
Future<({int exitCode, String stdout})> runKeyStoreProcess(
  String executable,
  List<String> arguments, {
  String? stdin,
}) async {
  final process = await Process.start(executable, arguments);
  final output = process.stdout.transform(utf8.decoder).join();
  final drained = process.stderr.drain<void>();
  if (stdin != null) process.stdin.write(stdin);
  await process.stdin.close();
  final exitCode = await process.exitCode.timeout(
    const Duration(seconds: 30),
    onTimeout: () {
      process.kill();
      return -1;
    },
  );
  await drained;
  return (exitCode: exitCode, stdout: await output);
}
