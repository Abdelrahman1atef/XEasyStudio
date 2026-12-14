import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../../design_system/design_system.dart';
import '../../src/product.dart';

/// The colours of the terminal's frame (tabs, quick commands): the CRT
/// phosphor palette or the IDE theme.
class TerminalChrome {
  const TerminalChrome({
    required this.crt,
    required this.background,
    required this.panel,
    required this.foreground,
    required this.dim,
    required this.accent,
    required this.border,
    required this.link,
    required this.ok,
    required this.bad,
  });

  /// The CRT palette for [phosphor] (`green` or `amber`).
  factory TerminalChrome.crt(String phosphor) => phosphor == 'amber'
      ? const TerminalChrome(
          crt: true,
          background: Color(0xFF0E0903),
          panel: Color(0xFF160F05),
          foreground: Color(0xFFFFB627),
          dim: Color(0xFF9A6E1E),
          accent: Color(0xFFFFCC4D),
          border: Color(0xFF3A2A0E),
          link: Color(0xFFFFE08A),
          ok: Color(0xFF7CE38B),
          bad: Color(0xFFFF6B4A),
        )
      : const TerminalChrome(
          crt: true,
          background: Color(0xFF040B06),
          panel: Color(0xFF07130A),
          foreground: Color(0xFF4AF58A),
          dim: Color(0xFF2E8F52),
          accent: Color(0xFF8CFFB4),
          border: Color(0xFF123A20),
          link: Color(0xFFB8FFD2),
          ok: Color(0xFF4AF58A),
          bad: Color(0xFFFF6B5E),
        );

  /// The plain IDE look.
  factory TerminalChrome.ide(XColors c) => TerminalChrome(
    crt: false,
    background: c.console,
    panel: c.surface,
    foreground: c.textPrimary,
    dim: c.textMuted,
    accent: c.primary,
    border: c.border,
    link: c.info,
    ok: c.success,
    bad: c.error,
  );

  final bool crt;
  final Color background;
  final Color panel;
  final Color foreground;
  final Color dim;
  final Color accent;
  final Color border;
  final Color link;

  /// Command state colours: they stay green and red in every look.
  final Color ok;
  final Color bad;

  /// A soft glow around [color] (CRT only).
  List<BoxShadow> glow(Color color, {double strength = 1}) => crt
      ? [
          BoxShadow(
            color: color.withValues(alpha: 0.35 * strength),
            blurRadius: 10 * strength,
          ),
        ]
      : const [];

  /// Text glow (CRT only).
  List<Shadow> textGlow(Color color) =>
      crt ? [Shadow(color: color.withValues(alpha: 0.7), blurRadius: 6)] : [];
}

/// The xterm colours for the CRT look: ANSI colours tinted toward the
/// phosphor, except red and green, which stay red and green in both
/// phosphors so success and failure read right.
TerminalTheme crtTheme(String phosphor) {
  final chrome = TerminalChrome.crt(phosphor);
  final amber = phosphor == 'amber';
  Color c(int green, int ambr) => Color(amber ? ambr : green);
  return TerminalTheme(
    cursor: chrome.accent,
    selection: chrome.foreground.withValues(alpha: 0.28),
    foreground: chrome.foreground,
    background: chrome.background,
    black: c(0xFF0A140D, 0xFF140E05),
    red: c(0xFFFF6B5E, 0xFFFF5A4A),
    green: c(0xFF4AF58A, 0xFF7CE38B),
    yellow: c(0xFFD7FF6B, 0xFFFFD15C),
    blue: c(0xFF5FD7C7, 0xFFE8B66A),
    magenta: c(0xFFB5F5A0, 0xFFFF9F6B),
    cyan: c(0xFF7CFFD9, 0xFFFFC98A),
    white: c(0xFFB8F5C8, 0xFFFFDCA0),
    brightBlack: chrome.dim,
    brightRed: c(0xFFFF8F84, 0xFFFF8070),
    brightGreen: c(0xFF8CFFB4, 0xFF9CF0A8),
    brightYellow: c(0xFFE9FF9C, 0xFFFFE08A),
    brightBlue: c(0xFF8FEDE1, 0xFFF5CE8F),
    brightMagenta: c(0xFFD3FFC4, 0xFFFFBC94),
    brightCyan: c(0xFFAFFFE8, 0xFFFFDDB0),
    brightWhite: c(0xFFE8FFEF, 0xFFFFF1D6),
    searchHitBackground: chrome.accent.withValues(alpha: 0.35),
    searchHitBackgroundCurrent: chrome.accent,
    searchHitForeground: chrome.background,
  );
}

/// Scanlines, vignette and a soft phosphor bloom over the terminal, plus a
/// short flicker whenever [flickerKey] changes (a tab opened or switched).
/// Never takes pointer input.
class CrtOverlay extends StatefulWidget {
  const CrtOverlay({
    super.key,
    required this.chrome,
    required this.scanlines,
    required this.flickerKey,
  });

  final TerminalChrome chrome;
  final bool scanlines;
  final Object flickerKey;

  @override
  State<CrtOverlay> createState() => _CrtOverlayState();
}

class _CrtOverlayState extends State<CrtOverlay>
    with SingleTickerProviderStateMixin {
  late final _flicker = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );

  static final _flash = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 0.22), weight: 1),
    TweenSequenceItem(tween: Tween(begin: 0.22, end: 0.02), weight: 1),
    TweenSequenceItem(tween: Tween(begin: 0.02, end: 0.14), weight: 1),
    TweenSequenceItem(tween: Tween(begin: 0.14, end: 0.0), weight: 3),
  ]);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _play();
  }

  @override
  void didUpdateWidget(CrtOverlay old) {
    super.didUpdateWidget(old);
    if (old.flickerKey != widget.flickerKey) _play();
  }

  void _play() {
    if (MediaQuery.disableAnimationsOf(context)) return;
    unawaited(_flicker.forward(from: 0));
  }

  @override
  void dispose() {
    _flicker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = widget.chrome;
    return IgnorePointer(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              key: const Key('crt-overlay'),
              painter: CrtPainter(
                glow: chrome.foreground,
                scanlines: widget.scanlines,
              ),
            ),
            AnimatedBuilder(
              animation: _flicker,
              builder: (context, _) {
                final v = _flash.evaluate(_flicker);
                return v <= 0
                    ? const SizedBox.shrink()
                    : ColoredBox(color: chrome.foreground.withValues(alpha: v));
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the CRT glass: scanlines, a corner vignette and a centre bloom.
class CrtPainter extends CustomPainter {
  const CrtPainter({required this.glow, required this.scanlines});

  final Color glow;
  final bool scanlines;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          radius: 0.9,
          colors: [glow.withValues(alpha: 0.07), glow.withValues(alpha: 0)],
        ).createShader(rect),
    );
    if (scanlines) {
      final line = Paint()..color = const Color(0x2E000000);
      for (var y = 0.0; y < size.height; y += 3) {
        canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), line);
      }
    }
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const RadialGradient(
          radius: 1.15,
          colors: [Color(0x00000000), Color(0x00000000), Color(0x8C000000)],
          stops: [0, 0.6, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(CrtPainter old) =>
      old.glow != glow || old.scanlines != scanlines;
}

/// The boot screen shown over a new CRT tab: lines type in, then it fades
/// away. Skipped when the platform asks to reduce motion.
class CrtBootSplash extends StatefulWidget {
  const CrtBootSplash({
    super.key,
    required this.chrome,
    required this.lines,
    required this.onDone,
  });

  final TerminalChrome chrome;
  final List<String> lines;
  final VoidCallback onDone;

  @override
  State<CrtBootSplash> createState() => _CrtBootSplashState();
}

class _CrtBootSplashState extends State<CrtBootSplash>
    with SingleTickerProviderStateMixin {
  static const typing = Duration(milliseconds: 900);
  static const fading = Duration(milliseconds: 280);

  late final _clock = AnimationController(
    vsync: this,
    duration: typing + const Duration(milliseconds: 250) + fading,
  );

  int get _chars => widget.lines.fold(0, (n, l) => n + l.length);

  @override
  void initState() {
    super.initState();
    _clock.addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    unawaited(_clock.forward());
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = widget.chrome;
    final total = _clock.duration!.inMilliseconds;
    final style = XType.mono.copyWith(
      color: chrome.foreground,
      fontSize: 13,
      height: 1.5,
      shadows: chrome.textGlow(chrome.foreground),
    );
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _clock,
        builder: (context, _) {
          final ms = _clock.value * total;
          final shown = (ms / typing.inMilliseconds * _chars).floor();
          final fadeStart = total - fading.inMilliseconds;
          final opacity = ms <= fadeStart
              ? 1.0
              : 1 - (ms - fadeStart) / fading.inMilliseconds;
          var left = shown;
          final text = <String>[];
          for (final line in widget.lines) {
            if (left <= 0) break;
            text.add(line.substring(0, left.clamp(0, line.length)));
            left -= line.length;
          }
          final blink = (ms ~/ 160).isEven;
          return Opacity(
            opacity: opacity.clamp(0, 1),
            child: Container(
              key: const Key('crt-boot'),
              color: chrome.background,
              padding: const EdgeInsets.all(XSpace.s4),
              alignment: Alignment.topLeft,
              child: Text(
                '${text.join('\n')}${blink ? '█' : ' '}',
                style: style,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The boot screen's text for a shell opened in [folder].
List<String> crtBootLines({required String shell, required String folder}) => [
  '▓▓ ${productName.toUpperCase()} TERMINAL ▓▓',
  '',
  '> shell ....... $shell',
  '> folder ...... $folder',
  '> links ....... Ctrl+click to open',
  '> status ...... READY',
  '',
];
