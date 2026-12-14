import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../host/host_platform.dart';
import 'setup_tools.dart';
// page can show what is there before anything is installed. The doctor still
// decides readiness once the engine runs.

/// Looks for one tool on this PC. Faked in tests.
abstract class ToolProbe {
  Future<ToolFinding> find(SetupToolId id);
}

/// Runs a command and returns its exit code and output. Faked in tests.
typedef CommandRunner = Future<(int, String)> Function(
  String executable,
  List<String> arguments,
  Map<String, String> environment,
);

/// [ToolProbe] for Windows: the same places `setup/direct.ps1` and the
/// engine look in.
class WindowsToolProbe implements ToolProbe {
  WindowsToolProbe({
    this.host = const WindowsHost(),
    Map<String, String>? environment,
    CommandRunner? runner,
    this.arm64 = false,
  }) : _inherited = environment ?? Platform.environment,
       _runner = runner ?? _run;

  final HostPlatform host;
  final Map<String, String> _inherited;
  final CommandRunner _runner;
  final bool arm64;

  static Future<(int, String)> _run(
    String executable,
    List<String> arguments,
    Map<String, String> environment,
  ) async {
    try {
      final result = await Process.run(
        executable,
        arguments,
        environment: environment,
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      ).timeout(const Duration(seconds: 30));
      return (result.exitCode, '${result.stdout}\n${result.stderr}');
    } on Object {
      return (-1, '');
    }
  }

  /// The environment a new process gets now (PATH saved in the registry).
  Future<Map<String, String>> _env() async => {
    ..._inherited,
    ...await host.currentEnvironment(_inherited),
  };

  static String? _value(Map<String, String> env, String name) {
    for (final MapEntry(:key, :value) in env.entries) {
      if (key.toUpperCase() == name.toUpperCase()) return value;
    }
    return null;
  }

  /// [name] (`swift.exe`) in a PATH folder, skipping the Microsoft Store
  /// aliases that only open the Store.
  static String? onPath(Map<String, String> env, String name) {
    for (final dir in (_value(env, 'PATH') ?? '').split(';')) {
      if (dir.isEmpty || dir.toLowerCase().contains(r'\windowsapps')) continue;
      final candidate = p.windows.join(dir, name);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  static String? firstMatch(String text, String pattern) =>
      RegExp(pattern).firstMatch(text)?.group(1);

  @override
  Future<ToolFinding> find(SetupToolId id) async {
    final env = await _env();
    return switch (id) {
      SetupToolId.vs => _vs(env),
      SetupToolId.swift => _swift(env),
      SetupToolId.llvm => _llvm(env),
      SetupToolId.python => _python(env),
      SetupToolId.pymobiledevice3 => _pymobiledevice3(env),
      SetupToolId.git => _git(env),
      _ => const ToolFinding.missing(),
    };
  }

  /// `git.exe` on PATH: the engine looks for Git there. A Git that is
  /// installed but not on PATH does not count, and says so.
  Future<ToolFinding> _git(Map<String, String> env) async {
    final git = onPath(env, 'git.exe');
    if (git == null) {
      final roots = [
        ?_value(env, 'ProgramW6432'),
        ?_value(env, 'ProgramFiles'),
        if (_value(env, 'LOCALAPPDATA') case final local?)
          p.windows.join(local, 'Programs'),
      ];
      for (final root in roots) {
        final cmd = p.windows.join(root, 'Git', 'cmd');
        if (File(p.windows.join(cmd, 'git.exe')).existsSync()) {
          return ToolFinding.missing(
            'Git is in $cmd but not on PATH. Click Install to fix it.',
          );
        }
      }
      return const ToolFinding.missing();
    }
    final (code, out) = await _runner(git, ['--version'], env);
    final version = firstMatch(out, r'git version (\d+\.\d+\.\d+)');
    return code == 0
        ? ToolFinding.found(version: version, path: git)
        : const ToolFinding.missing();
  }

  Future<ToolFinding> _vs(Map<String, String> env) async {
    final root =
        _value(env, 'ProgramFiles(x86)') ?? _value(env, 'ProgramFiles') ?? '';
    final vswhere = p.windows.join(
      root,
      'Microsoft Visual Studio',
      'Installer',
      'vswhere.exe',
    );
    if (!File(vswhere).existsSync()) return const ToolFinding.missing();
    final component = arm64
        ? 'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
        : 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64';
    final (code, out) = await _runner(vswhere, [
      '-latest',
      '-products',
      '*',
      '-requires',
      component,
      '-property',
      'catalog_productDisplayVersion',
    ], env);
    final version = out.trim().split('\n').first.trim();
    return code == 0 && version.isNotEmpty
        ? ToolFinding.found(version: version)
        : const ToolFinding.missing();
  }

  /// `swift.exe` on PATH, else the newest per-user toolchain.
  Future<ToolFinding> _swift(Map<String, String> env) async {
    var swift = onPath(env, 'swift.exe');
    if (swift == null) {
      final local = _value(env, 'LOCALAPPDATA');
      final toolchains = local == null
          ? null
          : Directory(p.windows.join(local, 'Programs', 'Swift', 'Toolchains'));
      if (toolchains != null && toolchains.existsSync()) {
        final dirs = toolchains.listSync().whereType<Directory>().toList()
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final dir in dirs) {
          final exe = p.windows.join(dir.path, 'usr', 'bin', 'swift.exe');
          if (File(exe).existsSync()) {
            swift = exe;
            break;
          }
        }
      }
    }
    if (swift == null) return const ToolFinding.missing();
    final (_, out) = await _runner(swift, ['--version'], env);
    final version = firstMatch(out, r'Swift version (\d+\.\d+(?:\.\d+)?)');
    return version == null
        ? const ToolFinding.missing()
        : ToolFinding.found(version: version, path: swift);
  }

  /// Clang with ld64.lld next to it: `Program Files\LLVM` (where the engine
  /// looks), else PATH.
  Future<ToolFinding> _llvm(Map<String, String> env) async {
    final candidates = <String>[
      for (final name in ['ProgramW6432', 'ProgramFiles'])
        if (_value(env, name) case final root?)
          p.windows.join(root, 'LLVM', 'bin', 'clang.exe'),
      ?onPath(env, 'clang.exe'),
    ];
    for (final clang in candidates) {
      if (!File(clang).existsSync()) continue;
      if (!File(p.windows.join(p.windows.dirname(clang), 'ld64.lld.exe'))
          .existsSync()) {
        continue;
      }
      final (_, out) = await _runner(clang, ['--version'], env);
      final version = firstMatch(out, r'clang version (\d+\.\d+\.\d+)');
      if (version == null) continue;
      final major = int.parse(version.split('.').first);
      if (major < 20) {
        return ToolFinding.missing(
          'LLVM $version is too old (20 or newer is needed).',
        );
      }
      return ToolFinding.found(version: version, path: clang);
    }
    return const ToolFinding.missing();
  }

  /// A real Python 3.9+: the per-user install, then PATH, then `py -3`.
  Future<ToolFinding> _python(Map<String, String> env) async {
    final candidates = <(String, List<String>)>[];
    final local = _value(env, 'LOCALAPPDATA');
    if (local != null) {
      final programs = Directory(p.windows.join(local, 'Programs', 'Python'));
      if (programs.existsSync()) {
        final dirs = programs.listSync().whereType<Directory>().toList()
          ..sort((a, b) => b.path.compareTo(a.path));
        for (final dir in dirs) {
          final exe = p.windows.join(dir.path, 'python.exe');
          if (File(exe).existsSync()) candidates.add((exe, const []));
        }
      }
    }
    if (onPath(env, 'python.exe') case final python?) {
      candidates.add((python, const []));
    }
    if (onPath(env, 'py.exe') case final py?) {
      candidates.add((py, const ['-3']));
    }
    for (final (exe, prefix) in candidates) {
      final (code, out) = await _runner(exe, [
        ...prefix,
        '-c',
        'import sys; print(sys.executable); print("%d.%d.%d" % sys.version_info[:3])',
      ], env);
      if (code != 0) continue;
      final lines = out.trim().split(RegExp(r'\r?\n'));
      if (lines.length < 2) continue;
      final version = lines[1].trim();
      final parts = version.split('.').map(int.tryParse).toList();
      if (parts.length < 2 || parts[0] != 3 || (parts[1] ?? 0) < 9) continue;
      return ToolFinding.found(version: version, path: lines[0].trim());
    }
    return const ToolFinding.missing();
  }

  Future<ToolFinding> _pymobiledevice3(Map<String, String> env) async {
    final python = await _python(env);
    if (!python.found || python.path == null) {
      return const ToolFinding.missing('Needs Python first.');
    }
    final (code, out) = await _runner(python.path!, [
      '-m',
      'pip',
      'show',
      '--disable-pip-version-check',
      'pymobiledevice3',
    ], env);
    // Dart has no inline `(?m)`: that pattern threw, so this row always read
    // "Could not check" and asked to install pymobiledevice3 again.
    final version = RegExp(
      r'^Version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(out)?.group(1);
    return code == 0 && version != null
        ? ToolFinding.found(version: version, path: python.path)
        : const ToolFinding.missing();
  }
}
