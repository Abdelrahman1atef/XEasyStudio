import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/design_system/theme/x_theme.dart';
import 'package:xeasy_studio/features/icons/studio_controls.dart';
import 'package:xeasy_studio/features/icons/studio_model.dart';

void main() {
  test(
    'B4 an icon and a splash logo with the same file name stay apart',
    () async {
      final root = Directory.systemTemp.createTempSync('b4_');
      addTearDown(() => root.deleteSync(recursive: true));
      final project = Directory(p.join(root.path, 'app'))..createSync();
      final iconDir = Directory(p.join(root.path, 'icon'))..createSync();
      final splashDir = Directory(p.join(root.path, 'splash'))..createSync();
      final iconFile = File(p.join(iconDir.path, 'logo.png'))
        ..writeAsStringSync('ICON');
      final splashFile = File(p.join(splashDir.path, 'logo.png'))
        ..writeAsStringSync('SPLASH');

      // Create the icon, then the splash (the same names the panels use).
      final keptIcon = await keepInProject(
        project.path,
        iconFile.path,
        name: roleAssetName('icon', iconFile.path),
      );
      final keptSplash = await keepInProject(
        project.path,
        splashFile.path,
        name: roleAssetName('splash-logo', splashFile.path),
      );

      expect(keptIcon, isNot(keptSplash));
      expect(File(keptIcon).readAsStringSync(), 'ICON');
      expect(File(keptSplash).readAsStringSync(), 'SPLASH');
    },
  );

  testWidgets('B5 every colour field can be cleared', (tester) async {
    String? value = '#0A84FF';
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: xLightTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => StudioColor(
              label: 'Colour',
              value: value,
              onChanged: (next) => setState(() {
                calls++;
                value = next;
              }),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('clear-colour')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('clear-colour')));
    await tester.pump();
    expect(calls, 1);
    expect(value, isNull);
    // Nothing left to clear.
    expect(find.byKey(const ValueKey('clear-colour')), findsNothing);
  });

  testWidgets('B5 an "auto" colour field clears back to auto', (tester) async {
    String? value = '#FFFFFF';
    await tester.pumpWidget(
      MaterialApp(
        theme: xLightTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => StudioColor(
              label: 'Text colour',
              value: value,
              allowAuto: true,
              onChanged: (next) => setState(() => value = next),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('clear-colour')));
    await tester.pump();
    expect(value, 'auto');
  });
}
