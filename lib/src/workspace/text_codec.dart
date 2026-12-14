import 'dart:convert';
import 'dart:typed_data';

/// How a text file's bytes are encoded (spec 044 §3.1: kept as found).
enum TextEncodingKind {
  utf8('UTF-8'),
  utf8Bom('UTF-8 BOM'),
  utf16le('UTF-16 LE'),
  utf16be('UTF-16 BE'),
  latin1('ISO-8859-1');

  const TextEncodingKind(this.label);
  final String label;
}

/// A file's line ending. Mixed files are saved with the most common one.
enum LineEnding {
  lf('LF', '\n'),
  crlf('CRLF', '\r\n'),
  cr('CR', '\r');

  const LineEnding(this.label, this.value);
  final String label;
  final String value;
}

/// A decoded text file: [text] always uses `\n`; [lineEnding] and
/// [encoding] say how to write it back.
class DecodedText {
  const DecodedText(
    this.text, {
    this.encoding = TextEncodingKind.utf8,
    this.lineEnding = LineEnding.lf,
    this.binary = false,
  });

  final String text;
  final TextEncodingKind encoding;
  final LineEnding lineEnding;

  /// The bytes look binary (a NUL byte without a UTF-16 mark).
  final bool binary;
}

abstract final class TextCodec {
  /// Decodes [bytes]: byte-order marks first, then strict UTF-8, then
  /// ISO-8859-1 (which never fails).
  static DecodedText decode(List<int> bytes) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (_starts(data, const [0xEF, 0xBB, 0xBF])) {
      return _withEndings(
        utf8.decode(data.sublist(3), allowMalformed: true),
        TextEncodingKind.utf8Bom,
      );
    }
    if (_starts(data, const [0xFF, 0xFE])) {
      return _withEndings(
        _decodeUtf16(data.sublist(2), little: true),
        TextEncodingKind.utf16le,
      );
    }
    if (_starts(data, const [0xFE, 0xFF])) {
      return _withEndings(
        _decodeUtf16(data.sublist(2), little: false),
        TextEncodingKind.utf16be,
      );
    }
    final probe = data.length > 8000 ? data.sublist(0, 8000) : data;
    if (probe.contains(0)) {
      return DecodedText(latin1.decode(data), binary: true);
    }
    try {
      return _withEndings(utf8.decode(data), TextEncodingKind.utf8);
    } on FormatException {
      return _withEndings(latin1.decode(data), TextEncodingKind.latin1);
    }
  }

  /// Encodes [text] (with `\n` line breaks) back to bytes.
  static Uint8List encode(
    String text, {
    TextEncodingKind encoding = TextEncodingKind.utf8,
    LineEnding lineEnding = LineEnding.lf,
  }) {
    final withEndings = lineEnding == LineEnding.lf
        ? text
        : text.replaceAll('\n', lineEnding.value);
    switch (encoding) {
      case TextEncodingKind.utf8:
        return Uint8List.fromList(utf8.encode(withEndings));
      case TextEncodingKind.utf8Bom:
        return Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode(withEndings),
        ]);
      case TextEncodingKind.utf16le:
        return Uint8List.fromList([
          0xFF,
          0xFE,
          ..._encodeUtf16(withEndings, little: true),
        ]);
      case TextEncodingKind.utf16be:
        return Uint8List.fromList([
          0xFE,
          0xFF,
          ..._encodeUtf16(withEndings, little: false),
        ]);
      case TextEncodingKind.latin1:
        // Characters Latin-1 can't hold become '?', as other editors do.
        return Uint8List.fromList([
          for (final unit in withEndings.codeUnits) unit < 256 ? unit : 0x3F,
        ]);
    }
  }

  /// The most common line ending in [raw]; LF when there is none.
  static LineEnding detectLineEnding(String raw) {
    var crlf = 0, lf = 0, cr = 0;
    for (var i = 0; i < raw.length; i++) {
      final c = raw.codeUnitAt(i);
      if (c == 13) {
        if (i + 1 < raw.length && raw.codeUnitAt(i + 1) == 10) {
          crlf++;
          i++;
        } else {
          cr++;
        }
      } else if (c == 10) {
        lf++;
      }
    }
    if (crlf >= lf && crlf >= cr && crlf > 0) return LineEnding.crlf;
    if (cr > lf) return LineEnding.cr;
    return LineEnding.lf;
  }

  /// [raw] with every line ending turned into `\n`.
  static String normalize(String raw) =>
      raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  static DecodedText _withEndings(String raw, TextEncodingKind encoding) =>
      DecodedText(
        normalize(raw),
        encoding: encoding,
        lineEnding: detectLineEnding(raw),
      );

  static bool _starts(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  static String _decodeUtf16(Uint8List data, {required bool little}) {
    final units = <int>[];
    for (var i = 0; i + 1 < data.length; i += 2) {
      units.add(
        little ? data[i] | (data[i + 1] << 8) : (data[i] << 8) | data[i + 1],
      );
    }
    return String.fromCharCodes(units);
  }

  static List<int> _encodeUtf16(String text, {required bool little}) => [
    for (final unit in text.codeUnits)
      ...(little ? [unit & 0xFF, unit >> 8] : [unit >> 8, unit & 0xFF]),
  ];
}
