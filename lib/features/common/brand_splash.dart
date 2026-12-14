import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The three paths of the approved mark (`symbol-dark.svg`, viewBox 128x112).
const brandSymbolPaths = <String>[
  'M22 23 H40 Q44 23 47 27 L54 44 L47 54 Z',
  'M73 63 L93 85 Q98 92 108 94 H87 Q83 94 80 90 L65 73 Z',
  'M14 85 C7 85 6 96 14 99 C25 104 36 96 44 87 L86 31 C89 27 92 25 96 28 '
      'L101 32 Q104 34 106 30 L113 17 Q115 14 111 12 C96 4 83 4 73 16 '
      'C77 14 80 14 83 16 C74 20 68 27 62 36 L35 76 C28 86 23 92 20 91 '
      'C22 85 18 83 14 85 Z',
];

/// The mark's view box.
const brandSymbolViewBox = Size(128, 112);

/// The brand blue of the website's intro.
const brandSplashColor = Color(0xFF0A84FF);

/// Draw time of one path, the pause between paths, the fill that follows the
/// draw, and the fade at the end (the website's values).
const splashDraw = Duration(milliseconds: 750);
const splashStagger = Duration(milliseconds: 75);
const splashFillAfter = Duration(milliseconds: 500);
const splashFill = Duration(milliseconds: 240);
const splashFade = Duration(milliseconds: 180);

/// The shortest time the intro stays up, as on the website.
const splashMinimum = Duration(milliseconds: 1000);

/// The longest the intro waits for start-up. After this it leaves anyway: a
/// slow or stuck start-up never keeps the app behind it hidden for good.
const splashMaximum = Duration(seconds: 8);

/// The mark as a picture, for when it cannot be drawn from its paths.
const brandSymbolAsset = 'assets/brand/symbol-white.png';

/// Total length of the draw-then-fill timeline for [paths] paths.
Duration splashTimeline([int paths = 3]) =>
    splashStagger * (paths - 1) + splashFillAfter + splashFill;

/// Parses the absolute SVG path commands the mark uses (M L H V C Q Z).
/// Anything else (relative commands, arcs, exponents) is a programming
/// error: the mark is a fixed asset.
Path parseSvgPath(String data) {
  final path = Path();
  final tokens = RegExp(r'[A-Za-z]|-?\d*\.?\d+')
      .allMatches(data)
      .map((m) => m[0]!)
      .toList();
  final isCommand = RegExp(r'^[A-Za-z]$');
  var i = 0;
  var x = 0.0;
  var y = 0.0;
  var startX = 0.0;
  var startY = 0.0;
  double next() => double.parse(tokens[i++]);
  var command = '';
  while (i < tokens.length) {
    if (isCommand.hasMatch(tokens[i])) command = tokens[i++];
    switch (command) {
      case 'M':
        x = next();
        y = next();
        startX = x;
        startY = y;
        path.moveTo(x, y);
        command = 'L';
      case 'L':
        x = next();
        y = next();
        path.lineTo(x, y);
      case 'H':
        x = next();
        path.lineTo(x, y);
      case 'V':
        y = next();
        path.lineTo(x, y);
      case 'C':
        final x1 = next(), y1 = next(), x2 = next(), y2 = next();
        x = next();
        y = next();
        path.cubicTo(x1, y1, x2, y2, x, y);
      case 'Q':
        final x1 = next(), y1 = next();
        x = next();
        y = next();
        path.quadraticBezierTo(x1, y1, x, y);
      case 'Z':
        path.close();
        x = startX;
        y = startY;
      default:
        throw FormatException('Unsupported path command "$command"', data);
    }
  }
  return path;
}

/// The mark's paths parsed, with the length of each outline, so a frame does
/// not measure them again. `null` when any path cannot be read.
class BrandMark {
  BrandMark._(this.paths, this.lengths);

  final List<Path> paths;

  /// Per path: the outlines' lengths in order (a path can have several).
  final List<List<double>> lengths;

  static BrandMark? tryParse(List<String> data) {
    try {
      final paths = [for (final d in data) parseSvgPath(d)];
      if (paths.isEmpty) return null;
      final lengths = [
        for (final path in paths)
          [for (final m in path.computeMetrics()) m.length],
      ];
      return BrandMark._(paths, lengths);
    } on Object {
      return null;
    }
  }
}

/// Draws the mark: each path is stroked on over [splashDraw] (staggered by
/// [splashStagger]), then filled over [splashFill] while the stroke fades.
/// A failure while painting is reported once through [onError], never thrown.
class BrandSymbolPainter extends CustomPainter {
  BrandSymbolPainter({
    required this.progress,
    required this.timeline,
    required this.mark,
    this.onError,
  }) : super(repaint: progress);

  /// 0..1 across [timeline].
  final Animation<double> progress;
  final Duration timeline;

  /// The parsed mark; `null` (it could not be read) makes painting fail, which
  /// is reported through [onError] instead of being thrown.
  final BrandMark? mark;
  final VoidCallback? onError;
  bool _reported = false;

  double _window(double elapsedMs, double startMs, double lengthMs) =>
      ((elapsedMs - startMs) / lengthMs).clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size size) {
    try {
      _paint(canvas, size);
    } on Object {
      if (_reported) return;
      _reported = true;
      scheduleMicrotask(() => onError?.call());
    }
  }

  void _paint(Canvas canvas, Size size) {
    final mark = this.mark;
    if (mark == null) throw StateError('no mark');
    final scale = size.width / brandSymbolViewBox.width;
    canvas.scale(scale);
    final elapsed = progress.value * timeline.inMilliseconds;
    for (var n = 0; n < mark.paths.length; n++) {
      final delay = splashStagger.inMilliseconds * n.toDouble();
      final draw = Curves.easeOut.transform(
        _window(elapsed, delay, splashDraw.inMilliseconds.toDouble()),
      );
      final fill = Curves.easeOut.transform(
        _window(
          elapsed,
          delay + splashFillAfter.inMilliseconds,
          splashFill.inMilliseconds.toDouble(),
        ),
      );
      if (fill > 0) {
        canvas.drawPath(
          mark.paths[n],
          Paint()
            ..style = PaintingStyle.fill
            ..color = brandSplashColor.withValues(alpha: fill),
        );
      }
      if (draw > 0 && fill < 1) {
        final lengths = mark.lengths[n];
        var left = lengths.fold<double>(0, (sum, l) => sum + l) * draw;
        final stroke = Path();
        var index = 0;
        for (final metric in mark.paths[n].computeMetrics()) {
          if (left <= 0) break;
          final length = lengths[index++];
          stroke.addPath(
            metric.extractPath(0, math.min(left, length)),
            Offset.zero,
          );
          left -= length;
        }
        canvas.drawPath(
          stroke,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round
            ..color = brandSplashColor.withValues(alpha: 1 - fill),
        );
      }
    }
  }

  @override
  bool shouldRepaint(BrandSymbolPainter old) =>
      old.progress != progress || old.timeline != timeline || old.mark != mark;
}

/// Shows the brand intro over [child] at launch, then fades it out.
///
/// The app underneath builds and runs its own start-up (licence check, online
/// gate) from the first frame: the intro only covers it and never delays it.
/// It stays at least [minimum], waits for [ready] but never longer than
/// [maximum], and is skipped when the system asks for reduced motion. If the
/// mark cannot be drawn it shows the still picture of it instead. It shows
/// once per run of the app.
class BrandSplash extends StatefulWidget {
  const BrandSplash({
    super.key,
    required this.child,
    this.ready = true,
    this.minimum = splashMinimum,
    this.maximum = splashMaximum,
    this.onDone,
    this.markPaths = brandSymbolPaths,
  });

  final Widget child;

  /// Start-up has finished; the intro may leave once [minimum] has passed.
  final bool ready;

  final Duration minimum;

  /// The intro leaves after this even when [ready] is still false.
  final Duration maximum;

  /// Called once, when the intro is gone (also when it was skipped).
  final VoidCallback? onDone;

  /// The SVG path data of the mark (tests give broken data).
  final List<String> markPaths;

  /// The intro has played (or was skipped) in this run of the app: another
  /// [BrandSplash] built later does not show it a second time.
  static bool shownThisRun = false;

  @override
  State<BrandSplash> createState() => _BrandSplashState();
}

class _BrandSplashState extends State<BrandSplash>
    with TickerProviderStateMixin {
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: splashTimeline(),
  );
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: splashFade,
  );
  late final BrandMark? _mark = BrandMark.tryParse(widget.markPaths);
  Timer? _hold;
  Timer? _limit;
  bool _holdOver = false;
  bool _started = false;
  bool _gone = false;
  bool _leaving = false;

  /// The mark could not be drawn: show the still picture, no animation.
  late bool _still = _mark == null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (BrandSplash.shownThisRun ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _skip();
      return;
    }
    BrandSplash.shownThisRun = true;
    if (!_still) unawaited(_draw.forward());
    _hold = Timer(widget.minimum, () {
      _holdOver = true;
      _maybeLeave();
    });
    _limit = Timer(widget.maximum, () => _maybeLeave(force: true));
  }

  void _skip() {
    _gone = true;
    BrandSplash.shownThisRun = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onDone?.call());
  }

  @override
  void didUpdateWidget(BrandSplash old) {
    super.didUpdateWidget(old);
    _maybeLeave();
  }

  void _drawFailed() {
    if (!mounted || _still) return;
    setState(() => _still = true);
  }

  void _maybeLeave({bool force = false}) {
    if (_gone || _leaving) return;
    if (!force && !(_holdOver && widget.ready)) return;
    _leaving = true;
    _hold?.cancel();
    _limit?.cancel();
    void fadeOut() => _fade.forward().whenComplete(() {
      if (!mounted) return;
      setState(() => _gone = true);
      widget.onDone?.call();
    });
    // A forced leave does not wait for the draw to finish.
    if (_still || force) {
      fadeOut();
    } else {
      unawaited(_draw.forward().whenComplete(fadeOut));
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    _limit?.cancel();
    _draw.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_gone) return widget.child;
    final background = Theme.of(context).scaffoldBackgroundColor;
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        Positioned.fill(child: widget.child),
        Positioned.fill(
          child: ExcludeSemantics(
            child: FadeTransition(
              opacity: ReverseAnimation(_fade),
              child: ColoredBox(
                color: background,
                child: Center(
                  child: SizedBox(
                    width: 112,
                    height: 98,
                    child: _still
                        ? Image.asset(
                            brandSymbolAsset,
                            color: brandSplashColor,
                            filterQuality: FilterQuality.high,
                            matchTextDirection: false,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          )
                        : RepaintBoundary(
                            child: CustomPaint(
                              painter: BrandSymbolPainter(
                                progress: _draw,
                                timeline: splashTimeline(),
                                mark: _mark,
                                onError: _drawFailed,
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
