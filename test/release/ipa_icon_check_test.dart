// The app's own App Store icon check of an IPA: icon-set records (part 218)
// in Assets.car, including the marketing (1024 px) one, whichever engine built
// the IPA.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/release/ipa_icon_check.dart';

// Rendition attributes.
const _element = 1, _part = 2, _scale = 12, _idiom = 15, _identifier = 17;
const _xcrossOrder = [7, 13, 12, 15, 16, 9, 17, 1, 2];
const _otherOrder = [17, 2, 15, 12, 1, 7, 13, 16, 9];

/// A minimal BOM file: block 0 empty, then the added blocks.
class _Bom {
  final List<Uint8List> _blocks = [Uint8List(0)];
  final Map<String, int> _vars = {};

  int add(List<int> bytes) {
    _blocks.add(Uint8List.fromList(bytes));
    return _blocks.length - 1;
  }

  void variable(String name, int block) => _vars[name] = block;

  Uint8List finish() {
    final out = BytesBuilder()..add(Uint8List(32));
    final addresses = <int>[];
    for (final block in _blocks) {
      addresses.add(out.length);
      out.add(block);
    }
    final indexOffset = out.length;
    final index = ByteData(4 + _blocks.length * 8)
      ..setUint32(0, _blocks.length);
    for (var i = 0; i < _blocks.length; i++) {
      index
        ..setUint32(4 + i * 8, addresses[i])
        ..setUint32(8 + i * 8, _blocks[i].length);
    }
    out.add(index.buffer.asUint8List());
    final varsOffset = out.length;
    final vars = BytesBuilder()..add(_be32(_vars.length));
    _vars.forEach((name, id) {
      vars
        ..add(_be32(id))
        ..addByte(name.length)
        ..add(ascii.encode(name));
    });
    out.add(vars.toBytes());
    final bytes = out.toBytes();
    final header = ByteData.sublistView(bytes);
    bytes.setRange(0, 8, ascii.encode('BOMStore'));
    header
      ..setUint32(8, 1)
      ..setUint32(12, _blocks.length)
      ..setUint32(16, indexOffset)
      ..setUint32(20, index.lengthInBytes)
      ..setUint32(24, varsOffset)
      ..setUint32(28, vars.length);
    return bytes;
  }
}

List<int> _be32(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

/// An Assets.car whose RENDITIONS hold [keys] (attribute → value), split over
/// two leaves under a root path when [twoLevels].
Uint8List _car(
  List<Map<int, int>> keys, {
  List<int> order = _xcrossOrder,
  bool twoLevels = false,
}) {
  final bom = _Bom();
  final format = ByteData(12 + order.length * 4)
    ..setUint32(0, 0x6B666D74, Endian.little)
    ..setUint32(4, 0, Endian.little)
    ..setUint32(8, order.length, Endian.little);
  for (final (i, attribute) in order.indexed) {
    format.setUint32(12 + i * 4, attribute, Endian.little);
  }
  bom.variable('KEYFORMAT', bom.add(format.buffer.asUint8List()));

  List<(int, int)> entries(List<Map<int, int>> group) => [
    for (final key in group)
      (
        bom.add(ascii.encode('CTSI')),
        bom.add([
          for (final attribute in order) ...[
            (key[attribute] ?? 0) & 0xff,
            (key[attribute] ?? 0) >> 8,
          ],
        ]),
      ),
  ];

  int path({required bool leaf, required List<(int, int)> pairs}) {
    final data = ByteData(12 + pairs.length * 8)
      ..setUint16(0, leaf ? 1 : 0)
      ..setUint16(2, pairs.length);
    for (final (i, (value, key)) in pairs.indexed) {
      data
        ..setUint32(12 + i * 8, value)
        ..setUint32(16 + i * 8, key);
    }
    return bom.add(data.buffer.asUint8List());
  }

  final int root;
  if (twoLevels) {
    final half = keys.length ~/ 2;
    final left = path(leaf: true, pairs: entries(keys.sublist(0, half)));
    final right = path(leaf: true, pairs: entries(keys.sublist(half)));
    root = path(
      leaf: false,
      pairs: [(left, bom.add([0])), (right, bom.add([1]))],
    );
  } else {
    root = path(leaf: true, pairs: entries(keys));
  }
  final tree = ByteData(21)
    ..setUint32(0, 0x74726565)
    ..setUint32(4, 1)
    ..setUint32(8, root)
    ..setUint32(12, 4096)
    ..setUint32(16, twoLevels ? 3 : 1);
  bom.variable('RENDITIONS', bom.add(tree.buffer.asUint8List()));
  return bom.finish();
}

Map<int, int> _bitmap(int idiom, int scale) => {
  _element: 85,
  _part: 220,
  _idiom: idiom,
  _scale: scale,
  _identifier: 4242,
};

Map<int, int> _iconSet(int idiom) => {
  _element: 85,
  _part: 218,
  _idiom: idiom,
  _scale: 1,
  _identifier: 4242,
};

/// What a fixed engine writes: bitmaps plus iPhone, iPad and marketing sets.
final _good = [
  _bitmap(1, 2),
  _bitmap(1, 3),
  _bitmap(2, 2),
  _bitmap(6, 1),
  _iconSet(1),
  _iconSet(2),
  _iconSet(6),
];

/// What an engine without the fix wrote: the bitmaps only.
final _noIconSets = [_bitmap(1, 2), _bitmap(1, 3), _bitmap(2, 2), _bitmap(6, 1)];

/// A zip of [files] (deflated when [deflate]).
Uint8List _zip(Map<String, List<int>> files, {bool deflate = true}) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  for (final MapEntry(key: name, value: raw) in files.entries) {
    final data = deflate ? ZLibEncoder(raw: true).convert(raw) : raw;
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    final local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(8, deflate ? 8 : 0, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, raw.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(local.buffer.asUint8List())
      ..add(nameBytes)
      ..add(data);
    final entry = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(10, deflate ? 8 : 0, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, raw.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central
      ..add(entry.buffer.asUint8List())
      ..add(nameBytes);
  }
  final cdOffset = out.length;
  out.add(central.toBytes());
  final end = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, files.length, Endian.little)
    ..setUint16(10, files.length, Endian.little)
    ..setUint32(12, central.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(end.buffer.asUint8List());
  return out.toBytes();
}

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('ipa_icon_'));
  tearDown(() => temp.deleteSync(recursive: true));

  File ipa(Map<String, List<int>> files, {bool deflate = true}) =>
      File(p.join(temp.path, 'app.ipa'))
        ..writeAsBytesSync(_zip(files, deflate: deflate));

  group('catalog', () {
    test('a fixed engine\'s catalog has the App Store icon', () {
      final result = IpaIconCheck.checkCatalog(_car(_good));
      expect(result.status, IpaIconStatus.ok);
      expect(result.message, contains('3 icon-set records'));
    });

    test('the key order is read from KEYFORMAT, not assumed', () {
      expect(
        IpaIconCheck.checkCatalog(_car(_good, order: _otherOrder)).status,
        IpaIconStatus.ok,
      );
      expect(
        IpaIconCheck.checkCatalog(_car(_noIconSets, order: _otherOrder)).status,
        IpaIconStatus.missing,
      );
    });

    test('trees deeper than one leaf are walked', () {
      expect(
        IpaIconCheck.checkCatalog(_car(_good, twoLevels: true)).status,
        IpaIconStatus.ok,
      );
    });

    test('no icon-set records (an engine without the fix): blank icon', () {
      final result = IpaIconCheck.checkCatalog(_car(_noIconSets));
      expect(result.status, IpaIconStatus.missing);
      expect(result.message, contains('no icon-set records'));
      expect(result.message, contains('blank app icon'));
      expect(result.message, contains('original xcross from GitHub'));
    });

    test('icon sets without the marketing one: no App Store icon', () {
      final result = IpaIconCheck.checkCatalog(
        _car([..._noIconSets, _iconSet(1), _iconSet(2)]),
      );
      expect(result.status, IpaIconStatus.missing);
      expect(result.message, contains('1024 px'));
    });

    test('a file that is not a catalog is reported, not thrown', () {
      final result = IpaIconCheck.checkCatalog(
        Uint8List.fromList(List.filled(64, 7)),
      );
      expect(result.status, IpaIconStatus.missing);
      expect(result.message, contains('cannot be read'));
    });
  });

  group('IPA', () {
    test('reads the app\'s Assets.car, deflated or stored', () async {
      for (final deflate in [true, false]) {
        final file = ipa({
          'Payload/Runner.app/Info.plist': utf8.encode('<plist/>'),
          'Payload/Runner.app/Assets.car': _car(_good),
        }, deflate: deflate);
        expect((await IpaIconCheck.check(file)).status, IpaIconStatus.ok);
      }
    });

    test('an IPA built without the fix is caught', () async {
      final file = ipa({'Payload/Runner.app/Assets.car': _car(_noIconSets)});
      expect((await IpaIconCheck.check(file)).missing, isTrue);
    });

    test('a framework\'s catalog is not the app\'s', () async {
      final file = ipa({
        'Payload/Runner.app/Info.plist': utf8.encode('<plist/>'),
        'Payload/Runner.app/Frameworks/X.framework/Assets.car': _car(_good),
      });
      final result = await IpaIconCheck.check(file);
      expect(result.status, IpaIconStatus.missing);
      expect(result.message, contains('no Assets.car'));
    });

    test('a file that is not a zip is unknown, never blocking', () async {
      final file = File(p.join(temp.path, 'broken.ipa'))
        ..writeAsStringSync('not a zip');
      expect((await IpaIconCheck.check(file)).status, IpaIconStatus.unknown);
    });

    test('latestIpa is the newest one publish would upload', () async {
      expect(IpaIconCheck.latestIpa(temp.path), isNull);
      final folder = Directory(p.join(temp.path, 'build', 'xcross-ios', 'ipa'))
        ..createSync(recursive: true);
      final old = File(p.join(folder.path, 'old.ipa'))..writeAsStringSync('');
      old.setLastModifiedSync(DateTime(2026));
      final fresh = File(p.join(folder.path, 'new.ipa'))
        ..writeAsStringSync('');
      File(p.join(folder.path, 'notes.txt')).writeAsStringSync('');
      expect(IpaIconCheck.latestIpa(temp.path)?.path, fresh.path);
    });
  });
}
