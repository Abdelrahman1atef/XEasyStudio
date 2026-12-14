import 'dart:convert';
import 'dart:io';

import '../engine/sha256.dart';
// lowercase SHA-256 of the OS machine ID plus an app salt. The raw ID is read
// here, hashed at once, and never stored, sent or logged.

/// A fixed app salt, so the same PC hashes differently here than anywhere else.
const machineIdSalt = 'xeasystudio.machine.v1';

/// The hash the server receives for [rawId].
String hashMachineId(String rawId, {String salt = machineIdSalt}) =>
    Sha256.hex(utf8.encode('${rawId.trim().toLowerCase()}|$salt'));

/// The OS machine ID: Windows `MachineGuid`, Linux `/etc/machine-id`.
/// Null when it cannot be read (the caller falls back to a random ID).
String? readOsMachineId() {
  try {
    if (Platform.isWindows) {
      final out = Process.runSync('reg', const [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]).stdout.toString();
      final match = RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)').firstMatch(out);
      return match?.group(1);
    }
    if (Platform.isLinux) {
      for (final path in const [
        '/etc/machine-id',
        '/var/lib/dbus/machine-id',
      ]) {
        final file = File(path);
        if (file.existsSync()) {
          final id = file.readAsStringSync().trim();
          if (id.isNotEmpty) return id;
        }
      }
    }
  } on Object {
    // Fall through: no stable ID.
  }
  return null;
}

/// The ID to register for a new install: hashed OS ID, or null if unreadable.
String? hashedOsMachineId() {
  final raw = readOsMachineId();
  return raw == null || raw.isEmpty ? null : hashMachineId(raw);
}

/// The PC name and OS shown to the owner and in "in use on another PC".
/// They identify nothing; the server cleans and caps them.
({String name, String os}) pcInfo() {
  var name = '';
  try {
    name = Platform.localHostname;
  } on Object {
    name = '';
  }
  final os = Platform.isWindows
      ? 'Windows'
      : Platform.isLinux
      ? 'Linux'
      : Platform.operatingSystem;
  return (name: name.length > 80 ? name.substring(0, 80) : name, os: os);
}
