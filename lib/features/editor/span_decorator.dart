import 'package:flutter/painting.dart';

/// A style laid over [start, end) of a line (0-based UTF-16 columns).
class SpanDecoration {
  const SpanDecoration(this.start, this.end, this.style);
  final int start;
  final int end;
  final TextStyle style;
}

/// [span] (a highlighted line) with [decorations] merged into the runs they
/// cover. The text never changes; only styles are added.
TextSpan decorateSpan(TextSpan span, List<SpanDecoration> decorations) {
  if (decorations.isEmpty) return span;
  final runs = <(String, TextStyle?)>[];
  void flatten(InlineSpan node, TextStyle? inherited) {
    if (node is! TextSpan) return;
    final style = inherited == null ? node.style : inherited.merge(node.style);
    final text = node.text;
    if (text != null && text.isNotEmpty) runs.add((text, style));
    for (final child in node.children ?? const <InlineSpan>[]) {
      flatten(child, style);
    }
  }

  flatten(span, null);
  // Split points: every decoration edge.
  final cuts = <int>{};
  for (final d in decorations) {
    cuts
      ..add(d.start)
      ..add(d.end);
  }
  final children = <TextSpan>[];
  var position = 0;
  for (final (text, style) in runs) {
    var start = 0;
    final edges = [
      for (final cut in cuts)
        if (cut > position && cut < position + text.length) cut - position,
    ]..sort();
    for (final edge in [...edges, text.length]) {
      if (edge <= start) continue;
      final piece = text.substring(start, edge);
      final absolute = position + start;
      var pieceStyle = style;
      for (final d in decorations) {
        if (absolute >= d.start && absolute < d.end) {
          pieceStyle = (pieceStyle ?? const TextStyle()).merge(d.style);
        }
      }
      children.add(TextSpan(text: piece, style: pieceStyle));
      start = edge;
    }
    position += text.length;
  }
  return TextSpan(style: span.style, children: children);
}
