import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// The settings folder under [base]: [name] when it exists or when no [legacy]
/// one does (a new install); the [legacy] one while only it exists, as when
/// it could not be moved yet.
String resolveConfigFolder(
  p.Context path,
  String base, {
  required String name,
  required String legacy,
}) {
  final current = path.join(base, name);
  if (Directory(current).existsSync()) return current;
  final old = path.join(base, legacy);
  return Directory(old).existsSync() ? old : current;
}

/// Renames the [legacy] folder under [base] to [name] when only the old one
/// exists (the licence, sign-in, signing accounts, settings and the managed
/// engine all live in it). Returns whether it moved. A folder in use cannot be
/// renamed on Windows; that is not an error, see [resolveConfigFolder].
bool migrateConfigFolder(
  p.Context path,
  String base, {
  required String name,
  required String legacy,
}) {
  final current = path.join(base, name);
  final old = path.join(base, legacy);
  if (Directory(current).existsSync() || !Directory(old).existsSync()) {
    return false;
  }
  try {
    Directory(old).renameSync(current);
    return true;
  } on FileSystemException {
    return false;
  }
}

/// The few things that differ between a Windows and a Linux host. Everything
/// else in the GUI is shared.
abstract class HostPlatform {
  const HostPlatform();

  /// The host this GUI runs on.
  factory HostPlatform.current() =>
      Platform.isWindows ? const WindowsHost() : const LinuxHost();

  String get name;

  /// Folder for the GUI's settings file.
  String configDirectory(Map<String, String> environment);

  /// Moves the settings folder from its old name (the product was called XCross
  /// Studio) to the current one, once. Call it before anything reads
  /// [configDirectory]. It never throws: a folder that is in use (the app or
  /// its engine still running from it) is not moved, [configDirectory] keeps
  /// answering with it, and the move is tried again at the next start.
  void migrateConfigDirectory(Map<String, String> environment) {}

  /// The command that ends process [pid] and all of its children.
  List<String> killTreeCommand(int pid);

  /// The command that opens [path] in the file manager.
  List<String> openFolderCommand(String path);

  /// Opens [target] (folder or URL) through the app's own runner so that what
  /// it opens is not ended with the app; `false` when the runner cannot, and
  /// [openFolderCommand] is used instead.
  Future<bool> openOutsideApp(String target);

  /// [executable] + [arguments], wrapped so the child leads its own process
  /// group when the OS needs that for [killTreeCommand] to reach the whole
  /// tree.
  (String, List<String>) groupLeader(String executable, List<String> arguments);

  /// Starts [executable] so that it keeps running after the app closes.
  /// Returns whether it started.
  Future<bool> startOutsideApp(String executable, List<String> arguments);

  /// Variables to give every child on top of [inherited]: the OS's saved
  /// environment as it is now. A running app keeps the environment it was
  /// started with, so without this a stale parent, or a PATH edited after the
  /// app started, decides which Flutter and Swift `xcross` finds.
  Future<Map<String, String>> currentEnvironment(Map<String, String> inherited);
}

/// Windows: `taskkill /T` follows the parent chain; Explorer opens folders.
class WindowsHost extends HostPlatform {
  const WindowsHost();

  @override
  String get name => 'Windows';

  static const _folder = 'XEasy Studio';

  /// The folder's name before the product was renamed.
  static const _legacyFolder = 'XCross Studio';

  String _base(Map<String, String> environment) =>
      environment['APPDATA'] ??
      p.windows.join(environment['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
  // rename needs the same migration as this one ([migrateConfigDirectory]).
  @override
  String configDirectory(Map<String, String> environment) =>
      resolveConfigFolder(
        p.windows,
        _base(environment),
        name: _folder,
        legacy: _legacyFolder,
      );

  @override
  void migrateConfigDirectory(Map<String, String> environment) {
    migrateConfigFolder(
      p.windows,
      _base(environment),
      name: _folder,
      legacy: _legacyFolder,
    );
  }

  @override
  List<String> killTreeCommand(int pid) => [
    'taskkill',
    '/PID',
    '$pid',
    '/T',
    '/F',
  ];

  @override
  List<String> openFolderCommand(String path) => ['explorer', path];

  /// The runner (windows/runner/child_processes.h) ends every child with the
  /// app, so Explorer, and a browser it starts, run outside that job.
  static const shellChannel = MethodChannel('xeasy_studio/shell');

  /// Flashes the taskbar button until Studio is in front again; `false`
  /// when Studio is already in front or the runner cannot (tests, Linux).
  static Future<bool> flashTaskbar() async {
    if (!Platform.isWindows) return false;
    try {
      return await shellChannel.invokeMethod<bool>('flash') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> openOutsideApp(String target) async {
    try {
      return await shellChannel.invokeMethod<bool>('open', target) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  (String, List<String>) groupLeader(
    String executable,
    List<String> arguments,
  ) => (executable, arguments);

  /// Starts [executable] outside the app's job (spec 045: the update
  /// installer must outlive the window it replaces).
  @override
  Future<bool> startOutsideApp(
    String executable,
    List<String> arguments,
  ) async {
    try {
      return await shellChannel.invokeMethod<bool>('start', [
            executable,
            ...arguments,
          ]) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static const _machineKey =
      r'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment';
  static const _userKey = r'HKCU\Environment';

  /// The variables saved in System settings (machine, then user), read from
  /// the registry for each child.
  @override
  Future<Map<String, String>> currentEnvironment(
    Map<String, String> inherited,
  ) async {
    Future<String> query(String key) async {
      try {
        final result = await Process.run('reg', ['query', key]);
        return result.exitCode == 0 ? '${result.stdout}' : '';
      } on ProcessException {
        return '';
      }
    }

    return mergeSaved(
      machine: await query(_machineKey),
      user: await query(_userKey),
      inherited: inherited,
    );
  }

  /// Windows composes a new process's environment from the machine variables,
  /// then the user variables (user wins), with `Path` as machine `Path`
  /// followed by user `Path`; `%NAME%` references are expanded. [machine]
  /// and [user] are `reg query` outputs. Keys keep [inherited]'s spelling
  /// (`Path`), since names are case-insensitive.
  static Map<String, String> mergeSaved({
    required String machine,
    required String user,
    required Map<String, String> inherited,
  }) {
    final machineValues = _parseRegQuery(machine);
    final userValues = _parseRegQuery(user);
    if (machineValues.isEmpty && userValues.isEmpty) return const {};
    String upper(String name) => name.toUpperCase();
    final saved = <String, String>{
      for (final MapEntry(:key, :value) in machineValues.entries)
        upper(key): value,
      for (final MapEntry(:key, :value) in userValues.entries)
        upper(key): value,
    };
    final machinePath = _valueOf(machineValues, 'PATH');
    final userPath = _valueOf(userValues, 'PATH');
    if (machinePath != null || userPath != null) {
      saved['PATH'] = [
        ?machinePath,
        ?userPath,
      ].where((part) => part.isNotEmpty).join(';');
    }
    final lookup = <String, String>{
      for (final MapEntry(:key, :value) in inherited.entries) upper(key): value,
      ...saved,
    };
    String expand(String value) => value.replaceAllMapped(
      RegExp('%([^%]+)%'),
      (match) => lookup[upper(match.group(1)!)] ?? match.group(0)!,
    );
    final spelling = {for (final key in inherited.keys) upper(key): key};
    final namesOf = {
      for (final key in [...machineValues.keys, ...userValues.keys])
        upper(key): key,
    };
    return {
      for (final MapEntry(:key, :value) in saved.entries)
        spelling[key] ?? namesOf[key] ?? key: expand(value),
    };
  }

  static String? _valueOf(Map<String, String> values, String name) {
    for (final MapEntry(:key, :value) in values.entries) {
      if (key.toUpperCase() == name) return value;
    }
    return null;
  }

  /// `    Name    REG_SZ    value` lines of a `reg query` output.
  static Map<String, String> _parseRegQuery(String output) {
    final values = <String, String>{};
    for (final line in const LineSplitter().convert(output)) {
      final match = RegExp(r'^\s{4}(.+?)\s{4}REG_(?:EXPAND_)?SZ(?:\s{4}(.*))?$')
          .firstMatch(line);
      if (match != null) values[match.group(1)!] = match.group(2) ?? '';
    }
    return values;
  }
}

/// Linux: the child is started through `setsid` (same pid, new process
/// group), so `kill -- -pid` ends xcross and the tools it started.
class LinuxHost extends HostPlatform {
  const LinuxHost();

  @override
  String get name => 'Linux';

  static const _folder = 'xeasy-studio';

  /// The folder's name before the product was renamed.
  static const _legacyFolder = 'xcross-studio';

  String _base(Map<String, String> environment) {
    final xdg = environment['XDG_CONFIG_HOME'];
    return xdg != null && xdg.isNotEmpty
        ? xdg
        : p.posix.join(environment['HOME'] ?? '.', '.config');
  }

  @override
  String configDirectory(Map<String, String> environment) =>
      resolveConfigFolder(
        p.posix,
        _base(environment),
        name: _folder,
        legacy: _legacyFolder,
      );

  @override
  void migrateConfigDirectory(Map<String, String> environment) {
    migrateConfigFolder(
      p.posix,
      _base(environment),
      name: _folder,
      legacy: _legacyFolder,
    );
  }

  @override
  List<String> killTreeCommand(int pid) => ['kill', '-TERM', '--', '-$pid'];

  @override
  List<String> openFolderCommand(String path) => ['xdg-open', path];

  /// `xdg-open` already hands off to the desktop.
  @override
  Future<bool> openOutsideApp(String target) async => false;

  @override
  (String, List<String>) groupLeader(
    String executable,
    List<String> arguments,
  ) => ('setsid', [executable, ...arguments]);

  @override
  Future<bool> startOutsideApp(
    String executable,
    List<String> arguments,
  ) async {
    try {
      await Process.start(
        executable,
        arguments,
        mode: ProcessStartMode.detached,
      );
      return true;
    } on ProcessException {
      return false;
    }
  }

  /// The login session's environment is the saved one: nothing to add.
  @override
  Future<Map<String, String>> currentEnvironment(
    Map<String, String> inherited,
  ) async => const {};
}
