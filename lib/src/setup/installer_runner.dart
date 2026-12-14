import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
// them (Start-Process uses ShellExecute, so an installer that asks for
// administrator rights gets the Windows prompt instead of failing), checks
// Authenticode signatures, and edits the user's PATH.

/// What `Get-AuthenticodeSignature` said about a file.
class SignatureCheck {
  const SignatureCheck({required this.status, required this.subject});

  /// `Valid`, `NotSigned`, `HashMismatch`, â€¦
  final String status;

  /// The signing certificate's subject, such as `CN=Apple Inc., O=Apple Inc.`.
  final String subject;

  /// Signed, the signature is valid, and [signer] (such as `O=Apple Inc.`) is
  /// part of the subject.
  bool matches(String signer) =>
      status == 'Valid' && subject.toLowerCase().contains(signer.toLowerCase());
}

/// One installer to run with administrator rights.
class ElevatedStep {
  const ElevatedStep({
    required this.id,
    required this.file,
    required this.arguments,
    required this.sha256,
  });

  final String id;
  final File file;
  final List<String> arguments;

  /// Checked again by the elevated script just before it runs the file, so a
  /// file swapped after Studio checked it is refused.
  final String sha256;
}

/// The administrator prompt was declined (or could not be shown).
class ElevationDeclined implements Exception {
  const ElevationDeclined();

  @override
  String toString() => 'Windows permission was not given.';
}

/// Runs installers and edits PATH. Faked in tests.
abstract class InstallerRunner {
  Future<SignatureCheck> signature(File file);

  /// Runs [file] (an `.exe`, or an `.msi` through msiexec) with [arguments]
  /// and returns its exit code.
  Future<int> run(File file, List<String> arguments);

  /// Runs [steps] one after another in one administrator PowerShell (one
  /// Windows prompt for all of them). Returns each step's exit code by id
  /// (-1: not run, -2: its file no longer matched its SHA-256). Throws
  /// [ElevationDeclined] when the prompt is declined.
  Future<Map<String, int>> runElevated(List<ElevatedStep> steps, Directory work);

  /// Adds [directories] to the user's PATH (saved, for new terminals and
  /// for the jobs Studio starts), skipping those already there.
  Future<void> addToUserPath(List<String> directories);

  /// Takes [directories] out of the user's PATH.
  Future<void> removeFromUserPath(List<String> directories);

  /// Free bytes on the drive that holds [path], or null when unknown.
  Future<int?> freeSpace(String path);
}

/// Exit codes that mean "installed" (3010: installed, restart Windows to
/// finish; 1641: the installer started that restart).
const installerOkCodes = {0, 3010, 1641};

/// [InstallerRunner] over Windows PowerShell 5.1 (on every Windows 10/11).
class WindowsInstallerRunner implements InstallerRunner {
  WindowsInstallerRunner({Map<String, String>? environment})
    : _environment = environment ?? Platform.environment;

  final Map<String, String> _environment;

  String get _powershell {
    final root = _environment['SystemRoot'] ?? r'C:\Windows';
    final path = p.windows.join(
      root,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    return File(path).existsSync() ? path : 'powershell.exe';
  }

  /// A PowerShell single-quoted string: nothing inside is expanded.
  static String quote(String value) => "'${value.replaceAll("'", "''")}'";

  /// One Windows command line from [arguments] (the MSVC rules), for
  /// Start-Process's -ArgumentList string.
  static String commandLine(List<String> arguments) => arguments.map((a) {
    if (a.isNotEmpty && !RegExp(r'[\s"]').hasMatch(a)) return a;
    final buffer = StringBuffer('"');
    var slashes = 0;
    for (final ch in a.split('')) {
      if (ch == r'\') {
        slashes++;
        continue;
      }
      if (ch == '"') {
        buffer.write(r'\' * (slashes * 2 + 1));
      } else {
        buffer.write(r'\' * slashes);
      }
      slashes = 0;
      buffer.write(ch);
    }
    buffer
      ..write(r'\' * (slashes * 2))
      ..write('"');
    return buffer.toString();
  }).join(' ');

  /// The Start-Process line for [file]: an `.msi` goes through msiexec.
  static String startLine(File file, List<String> arguments, {String extra = ''}) {
    final msi = file.path.toLowerCase().endsWith('.msi');
    final exe = msi ? 'msiexec.exe' : file.path;
    final args = msi ? ['/i', file.path, ...arguments] : arguments;
    final list = args.isEmpty ? '' : ' -ArgumentList ${quote(commandLine(args))}';
    return 'Start-Process -FilePath ${quote(exe)}$list -Wait -PassThru$extra';
  }

  Future<ProcessResult> _script(String script) => Process.run(
    _powershell,
    [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-EncodedCommand',
      base64.encode(_utf16le(script)),
    ],
    // A PSModulePath inherited from PowerShell 7 (Studio started from a pwsh
    // terminal) makes Windows PowerShell 5.1 load 7's modules, and then
    // Get-AuthenticodeSignature is missing: 5.1 builds its own without it.
    environment: childEnvironment(_environment),
    includeParentEnvironment: false,
  );

  /// [environment] without `PSModulePath`.
  static Map<String, String> childEnvironment(Map<String, String> environment) =>
      {
        for (final MapEntry(:key, :value) in environment.entries)
          if (key.toUpperCase() != 'PSMODULEPATH') key: value,
      };

  static List<int> _utf16le(String text) {
    final bytes = <int>[];
    for (final unit in text.codeUnits) {
      bytes
        ..add(unit & 0xff)
        ..add(unit >> 8);
    }
    return bytes;
  }

  @override
  Future<SignatureCheck> signature(File file) async {
    final result = await _script(
      '\$s = Get-AuthenticodeSignature -LiteralPath ${quote(file.path)}\n'
      "\$subject = if (\$s.SignerCertificate) { \$s.SignerCertificate.Subject } else { '' }\n"
      "Write-Output (\"{0}|{1}\" -f \$s.Status, \$subject)\n",
    );
    final line = '${result.stdout}'.trim().split('\n').last.trim();
    final bar = line.indexOf('|');
    if (result.exitCode != 0 || bar < 0) {
      return const SignatureCheck(status: 'Unknown', subject: '');
    }
    return SignatureCheck(
      status: line.substring(0, bar),
      subject: line.substring(bar + 1),
    );
  }

  @override
  Future<int> run(File file, List<String> arguments) async {
    final result = await _script(
      "\$ErrorActionPreference = 'Stop'\n"
      'try { \$p = ${startLine(file, arguments)}; exit \$p.ExitCode }\n'
      // Declined administrator prompt: ERROR_CANCELLED.
      'catch { exit 1223 }\n',
    );
    return result.exitCode;
  }

  @override
  Future<Map<String, int>> runElevated(
    List<ElevatedStep> steps,
    Directory work,
  ) async {
    await work.create(recursive: true);
    final results = File(p.join(work.path, 'elevated-results.json'));
    if (results.existsSync()) results.deleteSync();
    final script = File(p.join(work.path, 'elevated.ps1'));
    final body = StringBuffer()
      ..writeln("\$ErrorActionPreference = 'Continue'")
      ..writeln('\$results = @{}');
    for (final step in steps) {
      final id = quote(step.id);
      body
        ..writeln('\$results[$id] = -1')
        ..writeln(
          '\$hash = (Get-FileHash -LiteralPath ${quote(step.file.path)} '
          '-Algorithm SHA256).Hash.ToLowerInvariant()',
        )
        ..writeln('if (\$hash -ne ${quote(step.sha256.toLowerCase())}) {')
        ..writeln('  \$results[$id] = -2')
        ..writeln('} else {')
        ..writeln(
          '  try { \$p = ${startLine(step.file, step.arguments)}; '
          '\$results[$id] = \$p.ExitCode } catch { \$results[$id] = -1 }',
        )
        ..writeln('}');
    }
    body.writeln(
      '[IO.File]::WriteAllText(${quote(results.path)}, '
      '(\$results | ConvertTo-Json -Compress))',
    );
    // A BOM keeps PowerShell 5.1 reading non-ASCII paths correctly.
    script.writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('$body')]);
    final launch = await _script(
      "\$ErrorActionPreference = 'Stop'\n"
      'try {\n'
      "  \$p = Start-Process -FilePath 'powershell.exe' -Verb RunAs "
      '-WindowStyle Hidden -Wait -PassThru -ArgumentList '
      '${quote(commandLine(['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', script.path]))}\n'
      '  exit \$p.ExitCode\n'
      '} catch { exit 1223 }\n',
    );
    if (launch.exitCode == 1223 || !results.existsSync()) {
      if (launch.exitCode == 1223) throw const ElevationDeclined();
      return {for (final step in steps) step.id: -1};
    }
    final decoded = jsonDecode(
      results.readAsStringSync().replaceFirst('\uFEFF', ''),
    );
    return {
      for (final step in steps)
        step.id: decoded is Map && decoded[step.id] is int
            ? decoded[step.id] as int
            : -1,
    };
  }

  /// Edits the user's saved PATH, keeping its registry type (an expandable
  /// PATH keeps its `%USERPROFILE%` entries), then tells Windows so new
  /// terminals see it.
  Future<void> _editUserPath(List<String> add, List<String> remove) async {
    await _script(userPathScript(add, remove));
  }

  /// The PowerShell that edits `HKCU\<key>`'s `Path` (tests use a scratch
  /// key instead of `Environment`).
  static String userPathScript(
    List<String> add,
    List<String> remove, {
    String key = 'Environment',
    bool broadcast = true,
  }) {
    String list(List<String> values) =>
        values.isEmpty ? '@()' : '@(${values.map(quote).join(', ')})';
    final script = StringBuffer()
      ..writeln(
        '\$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey(${quote(key)})',
      )
      ..writeln(
        "\$value = \$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')",
      )
      ..writeln(
        "\$kind = try { \$key.GetValueKind('Path') } catch { "
        '[Microsoft.Win32.RegistryValueKind]::ExpandString }',
      )
      ..writeln("\$parts = @(\$value -split ';' | Where-Object { \$_ })")
      ..writeln('\$remove = ${list(remove)}')
      ..writeln(
        "\$parts = @(\$parts | Where-Object { \$remove -notcontains \$_.TrimEnd('\\') })",
      )
      ..writeln(
        'foreach (\$dir in ${list(add)}) { '
        'if (\$parts -notcontains \$dir) { \$parts += \$dir } }',
      )
      ..writeln("\$key.SetValue('Path', (\$parts -join ';'), \$kind)")
      ..writeln('\$key.Close()');
    if (broadcast) {
      // Setting any user variable through .NET broadcasts the change.
      script
        ..writeln(
          "[Environment]::SetEnvironmentVariable('XEASY_STUDIO_PATH_REFRESH', '1', 'User')",
        )
        ..writeln(
          "[Environment]::SetEnvironmentVariable('XEASY_STUDIO_PATH_REFRESH', \$null, 'User')",
        );
    }
    return '$script';
  }

  /// Runs [script] in Windows PowerShell 5.1; returns its exit code and
  /// output (checks on a real PC).
  Future<(int, String)> runScript(String script) async {
    final result = await _script(script);
    return (result.exitCode, '${result.stdout}${result.stderr}');
  }

  @override
  Future<void> addToUserPath(List<String> directories) =>
      _editUserPath(directories, const []);

  @override
  Future<void> removeFromUserPath(List<String> directories) =>
      _editUserPath(const [], [
        for (final d in directories) d.replaceFirst(RegExp(r'\\+$'), ''),
      ]);

  @override
  Future<int?> freeSpace(String path) async {
    final root = p.windows.rootPrefix(path);
    if (root.isEmpty) return null;
    final result = await _script(
      'Write-Output ([System.IO.DriveInfo]::new(${quote(root)}).AvailableFreeSpace)',
    );
    return int.tryParse('${result.stdout}'.trim());
  }
}
