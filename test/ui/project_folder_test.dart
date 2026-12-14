// Choosing the project: the top bar's Project chip opens the folder picker,
// and Overview edits the project path in place.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/features/common/project_folder.dart';
import 'package:xeasy_studio/src/state/settings.dart';

import 'app_test.dart' show pumpStudio, settle;

void main() {
  late Directory project;
  final systemPicker = pickProjectFolder;
  setUp(() => project = Directory.systemTemp.createTempSync('studio-project-'));
  tearDown(() {
    pickProjectFolder = systemPicker;
    project.deleteSync(recursive: true);
  });

  Finder pathField() => find.descendant(
    of: find.byKey(const ValueKey('project-path')),
    matching: find.byType(TextField),
  );

  testWidgets('the Project chip in the top bar opens the folder picker', (
    tester,
  ) async {
    var asked = 0;
    String? from = 'not asked';
    String? answer;
    pickProjectFolder = ({String? initialDirectory}) async {
      asked++;
      from = initialDirectory;
      return answer;
    };
    final settings = Settings();
    await pumpStudio(tester, settings: settings);

    // Cancelled: nothing changes.
    await tester.tap(find.byKey(const ValueKey('project-chip')));
    await settle(tester, 3);
    expect(asked, 1);
    expect(from, isNull, reason: 'no project yet');
    expect(settings.projectPath, isNull);

    answer = project.path;
    await tester.tap(find.byKey(const ValueKey('project-chip')));
    await settle(tester, 4);
    expect(settings.projectPath, project.path);
    expect(find.text('Project: ${p.basename(project.path)}'), findsOneWidget);

    // The next time it starts in the open project.
    await tester.tap(find.byKey(const ValueKey('project-chip')));
    await settle(tester, 3);
    expect(from, project.path);
  });

  testWidgets('Overview edits the project path in place', (tester) async {
    final other = Directory(p.join(project.path, 'other'))..createSync();
    final settings = Settings()..projectPath = project.path;
    await pumpStudio(tester, settings: settings);
    expect(pathField(), findsOneWidget);
    expect(
      tester.widget<TextField>(pathField()).controller!.text,
      project.path,
    );

    await tester.enterText(pathField(), other.path);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, 4);
    expect(settings.projectPath, other.path);

    await tester.enterText(pathField(), p.join(project.path, 'missing'));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, 4);
    expect(find.text('This folder does not exist.'), findsOneWidget);
  });

  testWidgets('Browse… on Overview opens the folder picker', (tester) async {
    pickProjectFolder = ({String? initialDirectory}) async => project.path;
    final settings = Settings();
    await pumpStudio(tester, settings: settings);
    expect(pathField(), findsOneWidget, reason: 'also with no project open');
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('project-path')),
        matching: find.text('Browse…'),
      ),
    );
    await settle(tester, 4);
    expect(settings.projectPath, project.path);
  });
}
