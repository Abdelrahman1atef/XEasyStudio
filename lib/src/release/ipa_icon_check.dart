import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

// Whether an App Store IPA carries its app icon the way App Store Connect
// reads it, checked by the app itself before an upload.
//
// App Store Connect takes the icon from the app's Assets.car: it starts from
// the icon-set record (rendition part 218) of each idiom, and the App Store
// icon is the record of the marketing idiom. An IPA from an xcross engine
// without the icon fix (an old build, the original xcross from GitHub) has
// none, and App Store Connect shows a blank placeholder icon. The app checks
// the file itself, so whichever engine built the IPA, a broken one is caught
// before it reaches Apple.

enum IpaIconStatus {
  /// The catalog has icon-set records, including the App Store one.
  ok,

  /// App Store Connect would show a blank icon; [IpaIconResult.message] says why.
  missing,

  /// The IPA could not be read; nothing is known.
  unknown,
}

class IpaIconResult {
  const IpaIconResult(this.status, this.message);

  final IpaIconStatus status;
  final String message;

  bool get missing => status == IpaIconStatus.missing;
}

abstract final class IpaIconCheck {
  static const _engineHint =
      'The IPA was built with an xcross engine that lacks the App Store icon '
      'fix (an old build, or the original xcross from GitHub). Install or '
      'update the engine from Setup (Requirements), build again, then upload.';

  /// The IPA `xcross publish` uploads when given none: the newest `.ipa` in
  /// `build/xcross-ios/ipa`, else in `build/xcross-ios`.
  static File? latestIpa(String projectRoot) {
    for (final folder in [
      p.join(projectRoot, 'build', 'xcross-ios', 'ipa'),
      p.join(projectRoot, 'build', 'xcross-ios'),
    ]) {
      final directory = Directory(folder);
      if (!directory.existsSync()) continue;
      final ipas =
          directory
              .listSync()
              .whereType<File>()
              .where((file) => file.path.toLowerCase().endsWith('.ipa'))
              .toList()
            ..sort(
              (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
            );
      if (ipas.isNotEmpty) return ipas.first;
    }
    return null;
  }

  static Future<IpaIconResult> check(File ipa) async {
    final Uint8List? car;
    try {
      car = await _readAppEntry(ipa, 'Assets.car');
    } on Object catch (error) {
      return IpaIconResult(
        IpaIconStatus.unknown,
        'Could not read ${p.basename(ipa.path)}: $error',
      );
    }
    if (car == null) {
      return const IpaIconResult(
        IpaIconStatus.missing,
        'The IPA has no Assets.car, so App Store Connect will show a blank '
        'app icon. $_engineHint',
      );
    }
    return checkCatalog(car);
  }

  /// The verdict for one Assets.car.
  static IpaIconResult checkCatalog(Uint8List car) {
    final ({int iconSets, int marketing}) counts;
    try {
      counts = _iconSetRecords(car);
    } on Object {
      return const IpaIconResult(
        IpaIconStatus.missing,
        'The IPA\'s Assets.car cannot be read as an asset catalog, so App '
        'Store Connect will show a blank app icon. $_engineHint',
      );
    }
    if (counts.iconSets == 0) {
      return const IpaIconResult(
        IpaIconStatus.missing,
        'The IPA\'s Assets.car has no icon-set records, so App Store Connect '
        'will show a blank app icon. $_engineHint',
      );
    }
    if (counts.marketing == 0) {
      return const IpaIconResult(
        IpaIconStatus.missing,
        'The IPA\'s Assets.car has no App Store (1024 px) icon record, so App '
        'Store Connect will show a blank app icon. $_engineHint',
      );
    }
    return IpaIconResult(
      IpaIconStatus.ok,
      'App Store icon found (${counts.iconSets} icon-set records).',
    );
  }

  // ----- Zip ----------------------------------------------------------------

  /// The bytes of `Payload/<name>.app/<entry>` (the app itself, not a
  /// framework inside it), or null when the IPA has no such file.
  static Future<Uint8List?> _readAppEntry(File ipa, String entry) async {
    final file = await ipa.open();
    try {
      final length = await file.length();
      final tailLength = length < 65557 ? length : 65557;
      await file.setPosition(length - tailLength);
      final tail = await file.read(tailLength);
      final tailData = ByteData.sublistView(tail);
      var eocd = -1;
      for (var i = tail.length - 22; i >= 0; i--) {
        if (tailData.getUint32(i, Endian.little) == 0x06054b50) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) throw const FormatException('not a zip file');
      final entries = tailData.getUint16(eocd + 10, Endian.little);
      final cdSize = tailData.getUint32(eocd + 12, Endian.little);
      final cdOffset = tailData.getUint32(eocd + 16, Endian.little);
      if (cdOffset == 0xffffffff || entries == 0xffff) {
        throw const FormatException('zip64 IPAs are not read');
      }
      await file.setPosition(cdOffset);
      final cd = await file.read(cdSize);
      final cdData = ByteData.sublistView(cd);
      final wanted = RegExp('^Payload/[^/]+\\.app/${RegExp.escape(entry)}\$');
      var cursor = 0;
      for (var i = 0; i < entries; i++) {
        if (cdData.getUint32(cursor, Endian.little) != 0x02014b50) {
          throw const FormatException('broken zip directory');
        }
        final method = cdData.getUint16(cursor + 10, Endian.little);
        final compressed = cdData.getUint32(cursor + 20, Endian.little);
        final nameLength = cdData.getUint16(cursor + 28, Endian.little);
        final extraLength = cdData.getUint16(cursor + 30, Endian.little);
        final commentLength = cdData.getUint16(cursor + 32, Endian.little);
        final localOffset = cdData.getUint32(cursor + 42, Endian.little);
        final name = utf8.decode(
          cd.sublist(cursor + 46, cursor + 46 + nameLength),
          allowMalformed: true,
        );
        cursor += 46 + nameLength + extraLength + commentLength;
        if (!wanted.hasMatch(name)) continue;
        await file.setPosition(localOffset);
        final local = ByteData.sublistView(await file.read(30));
        if (local.getUint32(0, Endian.little) != 0x04034b50) {
          throw const FormatException('broken zip entry');
        }
        await file.setPosition(
          localOffset +
              30 +
              local.getUint16(26, Endian.little) +
              local.getUint16(28, Endian.little),
        );
        final data = await file.read(compressed);
        return switch (method) {
          0 => data,
          8 => Uint8List.fromList(ZLibDecoder(raw: true).convert(data)),
          _ => throw FormatException('zip method $method is not read'),
        };
      }
      return null;
    } finally {
      await file.close();
    }
  }

  // ----- Assets.car (a BOM file) ----------------------------------------------

  static const _attributeIdiom = 15;
  static const _attributePart = 2;
  static const _partIconSet = 218;
  static const _idiomMarketing = 6;

  /// Icon-set records in RENDITIONS, and how many are the marketing idiom's.
  static ({int iconSets, int marketing}) _iconSetRecords(Uint8List car) {
    final data = ByteData.sublistView(car);
    if (ascii.decode(car.sublist(0, 8), allowInvalid: true) != 'BOMStore') {
      throw const FormatException('not a BOM file');
    }
    final indexOffset = data.getUint32(16);
    final blockCount = data.getUint32(indexOffset);
    Uint8List block(int id) {
      if (id <= 0 || id >= blockCount) {
        throw FormatException('block $id out of range');
      }
      final address = data.getUint32(indexOffset + 4 + id * 8);
      final length = data.getUint32(indexOffset + 8 + id * 8);
      return Uint8List.sublistView(car, address, address + length);
    }

    final variables = <String, int>{};
    final varsOffset = data.getUint32(24);
    final varCount = data.getUint32(varsOffset);
    var cursor = varsOffset + 4;
    for (var i = 0; i < varCount; i++) {
      final id = data.getUint32(cursor);
      final length = car[cursor + 4];
      variables[ascii.decode(
            car.sublist(cursor + 5, cursor + 5 + length),
            allowInvalid: true,
          )] =
          id;
      cursor += 5 + length;
    }

    // KEYFORMAT ('kfmt', little-endian): the attribute of each key slot.
    final format = ByteData.sublistView(block(variables['KEYFORMAT']!));
    if (format.getUint32(0, Endian.little) != 0x6B666D74) {
      throw const FormatException('no KEYFORMAT');
    }
    final slots = [
      for (var i = 0; i < format.getUint32(8, Endian.little); i++)
        format.getUint32(12 + i * 4, Endian.little),
    ];
    final partSlot = slots.indexOf(_attributePart);
    final idiomSlot = slots.indexOf(_attributeIdiom);
    if (partSlot < 0 || idiomSlot < 0) {
      throw const FormatException('KEYFORMAT has no part or idiom');
    }

    // RENDITIONS ('tree', big-endian); leaf keys are u16 LE slots.
    final tree = ByteData.sublistView(block(variables['RENDITIONS']!));
    if (tree.getUint32(0) != 0x74726565) {
      throw const FormatException('RENDITIONS is not a tree');
    }
    var iconSets = 0;
    var marketing = 0;
    final visited = <int>{};
    void walk(int pathId, int depth) {
      if (depth > 32 || !visited.add(pathId)) {
        throw const FormatException('RENDITIONS tree loops');
      }
      final path = ByteData.sublistView(block(pathId));
      final leaf = path.getUint16(0) == 1;
      final count = path.getUint16(2);
      for (var i = 0; i < count; i++) {
        final value = path.getUint32(12 + i * 8);
        final key = path.getUint32(16 + i * 8);
        if (!leaf) {
          walk(value, depth + 1);
          continue;
        }
        final keyBytes = ByteData.sublistView(block(key));
        int slot(int index) => index * 2 + 1 < keyBytes.lengthInBytes
            ? keyBytes.getUint16(index * 2, Endian.little)
            : 0;
        if (slot(partSlot) == _partIconSet) {
          iconSets++;
          if (slot(idiomSlot) == _idiomMarketing) marketing++;
        }
      }
    }

    walk(tree.getUint32(8), 0);
    return (iconSets: iconSets, marketing: marketing);
  }
}
