import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/common/brand_splash.dart';

Widget _app({
  bool reduceMotion = false,
  bool ready = true,
  VoidCallback? onDone,
  List<String> markPaths = brandSymbolPaths,
  Duration maximum = splashMaximum,
}) => MaterialApp(
  theme: ThemeData(scaffoldBackgroundColor: const Color(0xFF101114)),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: BrandSplash(
      ready: ready,
      onDone: onDone,
      markPaths: markPaths,
      maximum: maximum,
      child: child!,
    ),
  ),
  home: const Scaffold(body: Center(child: Text('app'))),
);

Finder get _intro => find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is BrandSymbolPainter,
);

void main() {
  // The intro shows once per run of the app; each test is a fresh run.
  setUp(() => BrandSplash.shownThisRun = false);

  test('AC-046-18 the mark has the three website paths and parses', () {
    expect(brandSymbolPaths, hasLength(3));
    for (final d in brandSymbolPaths) {
      final bounds = parseSvgPath(d).getBounds();
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(brandSymbolViewBox.width));
      expect(bounds.bottom, lessThanOrEqualTo(brandSymbolViewBox.height));
      expect(bounds.isEmpty, isFalse);
    }
    expect(() => parseSvgPath('M0 0 A5 5 0 0 1 9 9'), throwsFormatException);
  });

  test('AC-046-19 the timeline is the website draw plus stagger plus fill', () {
    expect(splashTimeline(), const Duration(milliseconds: 890));
    expect(splashMinimum, const Duration(seconds: 1));
    expect(splashFade, const Duration(milliseconds: 180));
  });

  testWidgets('AC-046-20 the intro draws over the app, then completes', (
    tester,
  ) async {
    var done = 0;
    await tester.pumpWidget(_app(onDone: () => done++));
    expect(find.text('app'), findsOneWidget);
    expect(_intro, findsOneWidget);

    await tester.pump(const Duration(milliseconds: 400));
    expect(_intro, findsOneWidget);
    expect(done, 0);

    // Past the minimum hold and the fade: gone, the app is all that is left.
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(_intro, findsNothing);
    expect(find.text('app'), findsOneWidget);
    expect(done, 1);
  });

  testWidgets('AC-046-21 the intro waits while start-up is not ready', (
    tester,
  ) async {
    await tester.pumpWidget(_app(ready: false));
    await tester.pump(const Duration(seconds: 3));
    expect(_intro, findsOneWidget);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(_intro, findsNothing);
  });

  testWidgets('AC-046-22 reduced motion skips the intro', (tester) async {
    var done = 0;
    await tester.pumpWidget(_app(reduceMotion: true, onDone: () => done++));
    await tester.pump();
    expect(_intro, findsNothing);
    expect(find.text('app'), findsOneWidget);
    expect(done, 1);
  });

  testWidgets('AC-046-39 a mark that cannot be read shows the still picture', (
    tester,
  ) async {
    var done = 0;
    await tester.pumpWidget(
      _app(markPaths: const ['M0 0 A5 5 0 0 1 9 9'], onDone: () => done++),
    );
    await tester.pump();
    // No animation is drawn; the app is covered by the still picture only.
    expect(_intro, findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('app'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(done, 1);
  });

  test(
    'AC-046-40 a failure while painting is reported once, never thrown',
    () async {
      // A painter without a mark throws while painting: the splash catches it.
      final progress = AnimationController(
        vsync: const TestVSync(),
        duration: splashTimeline(),
      );
      addTearDown(progress.dispose);
      var reported = 0;
      final painter = BrandSymbolPainter(
        progress: progress,
        timeline: splashTimeline(),
        mark: BrandMark.tryParse(const ['M0 0 A5 5 0 0 1 9 9']),
        onError: () => reported++,
      );
      final recorder = PictureRecorder();
      final canvas = Canvas(recorder);
      painter.paint(canvas, const Size(112, 98));
      painter.paint(canvas, const Size(112, 98));
      await Future<void>.delayed(Duration.zero);
      expect(reported, 1, reason: 'reported once, never thrown');
      expect(BrandMark.tryParse(const []), isNull);
    },
  );

  testWidgets(
    'AC-046-41 slow start-up: the intro leaves after the maximum wait',
    (tester) async {
      var done = 0;
      await tester.pumpWidget(
        _app(
          ready: false,
          maximum: const Duration(seconds: 4),
          onDone: () => done++,
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      expect(_intro, findsOneWidget, reason: 'still waiting for start-up');
      expect(done, 0);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(_intro, findsNothing);
      expect(find.text('app'), findsOneWidget);
      expect(done, 1);
    },
  );

  testWidgets('AC-046-42 the default maximum wait is bounded', (tester) async {
    expect(splashMaximum, const Duration(seconds: 8));
    expect(splashMaximum, greaterThan(splashMinimum));
    await tester.pumpWidget(_app(ready: false));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(_intro, findsNothing);
  });

  testWidgets('AC-046-43 the intro is shown once, never twice', (tester) async {
    await tester.pumpWidget(_app());
    expect(_intro, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(_intro, findsNothing);
    // A second splash built in the same run (a remount) is skipped.
    var done = 0;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(onDone: () => done++));
    await tester.pump();
    expect(_intro, findsNothing);
    expect(find.text('app'), findsOneWidget);
    expect(done, 1);
  });
}
