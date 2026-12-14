import 'package:flutter/material.dart';

/// Feature 048: iPhone frames drawn in code (no Apple artwork). Sizes are in
/// iPhone points and approximate; the screen inside keeps the live picture's
/// own size.
enum IphoneCut { none, notch, island }

@immutable
class IphoneFrameSpec {
  const IphoneFrameSpec({
    required this.side,
    required this.top,
    required this.bottom,
    required this.radius,
    required this.screenRadius,
    this.cut = IphoneCut.none,
    this.cutWidth = 0,
    this.cutHeight = 0,
    this.cutTop = 0,
    this.homeButton = false,
  });

  /// Bezel around the screen.
  final double side, top, bottom;

  /// Outer corner and display corner radius.
  final double radius, screenRadius;
  final IphoneCut cut;
  final double cutWidth, cutHeight, cutTop;
  final bool homeButton;
}

const _home = IphoneFrameSpec(
  side: 22,
  top: 96,
  bottom: 96,
  radius: 58,
  screenRadius: 0,
  homeButton: true,
);
const _notchX = IphoneFrameSpec(
  side: 13,
  top: 13,
  bottom: 13,
  radius: 52,
  screenRadius: 39,
  cut: IphoneCut.notch,
  cutWidth: 209,
  cutHeight: 30,
);
const _notchXR = IphoneFrameSpec(
  side: 15,
  top: 15,
  bottom: 15,
  radius: 56,
  screenRadius: 41.5,
  cut: IphoneCut.notch,
  cutWidth: 230,
  cutHeight: 33,
);
const _notch12 = IphoneFrameSpec(
  side: 13,
  top: 13,
  bottom: 13,
  radius: 60,
  screenRadius: 47.33,
  cut: IphoneCut.notch,
  cutWidth: 210,
  cutHeight: 32,
);
const _notch13 = IphoneFrameSpec(
  side: 12,
  top: 12,
  bottom: 12,
  radius: 59,
  screenRadius: 47.33,
  cut: IphoneCut.notch,
  cutWidth: 162,
  cutHeight: 33,
);
const _mini = IphoneFrameSpec(
  side: 12,
  top: 12,
  bottom: 12,
  radius: 55,
  screenRadius: 44,
  cut: IphoneCut.notch,
  cutWidth: 226,
  cutHeight: 33,
);
const _island = IphoneFrameSpec(
  side: 11,
  top: 11,
  bottom: 11,
  radius: 66,
  screenRadius: 55,
  cut: IphoneCut.island,
  cutWidth: 126,
  cutHeight: 37,
  cutTop: 11,
);
const _islandPro = IphoneFrameSpec(
  side: 9,
  top: 9,
  bottom: 9,
  radius: 69,
  screenRadius: 62,
  cut: IphoneCut.island,
  cutWidth: 126,
  cutHeight: 37,
  cutTop: 13,
);

/// Model id → (marketing name, frame).
const Map<String, (String, IphoneFrameSpec)> iphoneModels = {
  'iPhone10,1': ('iPhone 8', _home),
  'iPhone10,4': ('iPhone 8', _home),
  'iPhone10,2': ('iPhone 8 Plus', _home),
  'iPhone10,5': ('iPhone 8 Plus', _home),
  'iPhone10,3': ('iPhone X', _notchX),
  'iPhone10,6': ('iPhone X', _notchX),
  'iPhone11,2': ('iPhone XS', _notchX),
  'iPhone11,4': ('iPhone XS Max', _notchX),
  'iPhone11,6': ('iPhone XS Max', _notchX),
  'iPhone11,8': ('iPhone XR', _notchXR),
  'iPhone12,1': ('iPhone 11', _notchXR),
  'iPhone12,3': ('iPhone 11 Pro', _notchX),
  'iPhone12,5': ('iPhone 11 Pro Max', _notchX),
  'iPhone12,8': ('iPhone SE (2nd gen)', _home),
  'iPhone13,1': ('iPhone 12 mini', _mini),
  'iPhone13,2': ('iPhone 12', _notch12),
  'iPhone13,3': ('iPhone 12 Pro', _notch12),
  'iPhone13,4': ('iPhone 12 Pro Max', _notch12),
  'iPhone14,4': ('iPhone 13 mini', _mini),
  'iPhone14,5': ('iPhone 13', _notch13),
  'iPhone14,2': ('iPhone 13 Pro', _notch13),
  'iPhone14,3': ('iPhone 13 Pro Max', _notch13),
  'iPhone14,6': ('iPhone SE (3rd gen)', _home),
  'iPhone14,7': ('iPhone 14', _notch13),
  'iPhone14,8': ('iPhone 14 Plus', _notch13),
  'iPhone15,2': ('iPhone 14 Pro', _island),
  'iPhone15,3': ('iPhone 14 Pro Max', _island),
  'iPhone15,4': ('iPhone 15', _island),
  'iPhone15,5': ('iPhone 15 Plus', _island),
  'iPhone16,1': ('iPhone 15 Pro', _island),
  'iPhone16,2': ('iPhone 15 Pro Max', _island),
  'iPhone17,3': ('iPhone 16', _island),
  'iPhone17,4': ('iPhone 16 Plus', _island),
  'iPhone17,1': ('iPhone 16 Pro', _islandPro),
  'iPhone17,2': ('iPhone 16 Pro Max', _islandPro),
  'iPhone17,5': ('iPhone 16e', _notch13),
};

/// The frame for [productType]; unknown models are guessed from the
/// picture's shape (tall screens get a Dynamic Island, 16:9 a Home button).
IphoneFrameSpec frameFor(String? productType, {double? aspect}) {
  final known = iphoneModels[productType];
  if (known != null) return known.$2;
  final ratio = aspect == null || aspect == 0 ? 2.16 : 1 / aspect;
  return ratio < 1.9 ? _home : _island;
}

String? modelName(String? productType) => iphoneModels[productType]?.$1;

/// Lays out an iPhone of [spec] around a screen of [screen] points, scaled to
/// fit [box]: returns the frame rect and the screen rect inside it.
({Rect frame, Rect screen, double scale}) layoutIphone(
  IphoneFrameSpec spec,
  Size screen,
  Size box, {
  double padding = 16,
}) {
  final fw = screen.width + spec.side * 2;
  final fh = screen.height + spec.top + spec.bottom;
  final availW = (box.width - padding * 2).clamp(1.0, double.infinity);
  final availH = (box.height - padding * 2).clamp(1.0, double.infinity);
  final k = [availW / fw, availH / fh].reduce((a, b) => a < b ? a : b);
  final w = fw * k, h = fh * k;
  final frame = Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  final scr = Rect.fromLTWH(
    frame.left + spec.side * k,
    frame.top + spec.top * k,
    screen.width * k,
    screen.height * k,
  );
  return (frame: frame, screen: scr, scale: k);
}

/// Paints the body, side buttons and Home button behind the screen.
class IphoneBodyPainter extends CustomPainter {
  const IphoneBodyPainter({
    required this.spec,
    required this.frame,
    required this.scale,
    this.light = false,
  });

  final IphoneFrameSpec spec;
  final Rect frame;
  final double scale;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    final k = scale;
    final edge = light
        ? const [Color(0xFFF2F3F5), Color(0xFFC9CBCF), Color(0xFF9A9CA1)]
        : const [Color(0xFF4A4C52), Color(0xFF2A2B30), Color(0xFF16171A)];
    final outer = RRect.fromRectAndRadius(
      frame,
      Radius.circular(spec.radius * k),
    );

    // Side buttons first, so the body overlaps their inner edge.
    final button = Paint()..color = edge[1];
    final t = (3.2 * k).clamp(2.0, 6.0);
    void side(bool left, double y, double len) {
      final x = left ? frame.left - t + 1 : frame.right - 1;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, frame.top + frame.height * y, t, len * k),
          const Radius.circular(2),
        ),
        button,
      );
    }

    if (spec.homeButton) {
      side(true, .14, 26);
      side(true, .22, 48);
      side(true, .31, 48);
      side(false, .20, 62);
    } else {
      side(true, .17, 30);
      side(true, .25, 58);
      side(true, .34, 58);
      side(false, .27, 92);
    }

    canvas
      ..drawShadow(Path()..addRRect(outer), Colors.black, 18, false)
      ..drawRRect(
        outer,
        Paint()
          ..shader = LinearGradient(
            colors: edge,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ).createShader(frame),
      );
    final rim = (spec.homeButton ? 2.5 : 3.2) * k;
    canvas.drawRRect(
      outer.deflate(rim),
      Paint()
        ..color = spec.homeButton && light
            ? const Color(0xFFF4F4F6)
            : const Color(0xFF0A0A0C),
    );

    if (spec.homeButton) {
      final cx = frame.center.dx;
      final speakerY = frame.top + (spec.top / 2) * k;
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(cx, speakerY),
              width: 52 * k,
              height: 6 * k,
            ),
            Radius.circular(3 * k),
          ),
          Paint()..color = const Color(0xFF15161A),
        )
        ..drawCircle(
          Offset(cx, speakerY - 18 * k),
          5 * k,
          Paint()..color = const Color(0xFF1B2233),
        )
        ..drawCircle(
          Offset(cx, frame.bottom - (spec.bottom / 2) * k),
          29 * k,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = const Color(0x8C8C8C96),
        );
    }
  }

  @override
  bool shouldRepaint(IphoneBodyPainter old) =>
      old.spec != spec ||
      old.frame != frame ||
      old.scale != scale ||
      old.light != light;
}

/// Paints the notch or Dynamic Island over the live picture.
class IphoneCutPainter extends CustomPainter {
  const IphoneCutPainter({required this.spec, required this.scale});

  final IphoneFrameSpec spec;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    if (spec.cut == IphoneCut.none) return;
    final k = scale;
    final w = spec.cutWidth * k, h = spec.cutHeight * k;
    final black = Paint()..color = Colors.black;
    if (spec.cut == IphoneCut.notch) {
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH((size.width - w) / 2, 0, w, h),
          bottomLeft: Radius.circular(h * .7),
          bottomRight: Radius.circular(h * .7),
        ),
        black,
      );
    } else {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH((size.width - w) / 2, spec.cutTop * k, w, h),
          Radius.circular(h / 2),
        ),
        black,
      );
    }
    final lensY = (spec.cut == IphoneCut.notch ? 0 : spec.cutTop * k) + h / 2;
    canvas.drawCircle(
      Offset(size.width / 2 + w / 2 - h * .75, lensY),
      h * .16,
      Paint()..color = const Color(0xFF1B2233),
    );
  }

  @override
  bool shouldRepaint(IphoneCutPainter old) =>
      old.spec != spec || old.scale != scale;
}
