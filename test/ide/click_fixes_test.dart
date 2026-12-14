// Fixes found by the Windows click-through test (owner request 2026-11-12):
// split editors of one file, Back after a jump inside a file, Esc in the
// find bar and instant row selection.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';
import 'package:xeasy_studio/design_system/design_system.dart';
import 'package:xeasy_studio/features/editor/editor_model.dart';
import 'package:xeasy_studio/features/editor/find_panel.dart';
import 'package:xeasy_studio/features/editor/view_controller.dart';
import 'package:xeasy_studio/features/workbench/ide_widgets.dart';
import 'package:xeasy_studio/src/workspace/documents.dart';
import 'package:xeasy_studio/src/workspace/project_files.dart';

Widget _host(Widget child) => MaterialApp(
  theme: xDarkTheme(),
  home: Scaffold(body: child),
);

void main() {
  group('EditorViewController (two editors of one file)', () {
    test('each view hears the document, but not the other view', () {
      final shared = CodeLineEditingController.fromText('one\ntwo');
      final left = EditorViewController(shared);
      final right = EditorViewController(shared);
      var leftCalls = 0, rightCalls = 0;
      left.addListener(() => leftCalls++);
      right.addListener(() => rightCalls++);

      // An editor that mounts notifies through its own view only.
      right.notifyListeners();
      expect(leftCalls, 0);
      expect(rightCalls, 1);

      // A change to the document reaches both.
      shared.text = 'three';
      expect(leftCalls, 1);
      expect(rightCalls, 2);

      // A closed view stops listening; the document is not disposed.
      right.dispose();
      shared.text = 'four';
      expect(leftCalls, 2);
      expect(rightCalls, 2);
      expect(left.text, 'four');
      left.dispose();
      shared.dispose();
    });

    testWidgets('split and unsplit of one file throws nothing', (tester) async {
      final shared = CodeLineEditingController.fromText('a\nb\nc');
      var split = true;
      late StateSetter setOuter;
      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              setOuter = setState;
              return Row(
                children: [
                  Expanded(child: _Editor(key: const ValueKey('left'), shared)),
                  if (split)
                    Expanded(
                      child: _Editor(key: const ValueKey('right'), shared),
                    ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();
      setOuter(() => split = false);
      await tester.pump();
      setOuter(() => split = true);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(CodeEditor), findsNWidgets(2));
      shared.text = 'changed';
      await tester.pump();
      expect(tester.takeException(), isNull);
      // Let the editors' timers (caret blink) end with them.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      // As on the real app: re_editor's Android-only caret timer would
      // outlive the editor in a test that runs as Android.
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('Back after a jump (Ctrl+Alt+Left)', () {
    late Directory dir;
    late DocumentStore store;
    late String path;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('ide_nav');
      path = p.join(dir.path, 'a.dart');
      File(path)
          .writeAsStringSync(List.generate(40, (i) => 'line $i').join('\n'));
      store = DocumentStore(ProjectFileService(dir.path));
    });
    tearDown(() {
      store.dispose();
      dir.deleteSync(recursive: true);
    });

    test('a jump inside the same file can be undone with Back', () async {
      final editors = EditorArea(store);
      final tab = await editors.openFile(path);
      for (var i = 0; i < 20 && tab.document == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final doc = tab.document!;
      doc.select(30, 0);

      // A move of a line or two is not a jump.
      await editors.openFile(path, line: 29);
      expect(editors.canGoBack, isFalse);

      // Go to declaration twenty lines up is.
      await editors.openFile(path, line: 5);
      expect(editors.canGoBack, isTrue);
      await editors.goBack();
      expect(tab.pendingReveal?.line, 30);
    });
  });

  testWidgets('Esc in the find field closes the bar and gives the focus back', (
    tester,
  ) async {
    final shared = CodeLineEditingController.fromText('alpha beta alpha');
    final find0 = CodeFindController(shared);
    var closedCalls = 0;
    await tester.pumpWidget(
      _host(
        ListenableBuilder(
          listenable: find0,
          builder: (context, _) => FindPanel(
            controller: find0,
            readOnly: false,
            onClose: () => closedCalls++,
          ),
        ),
      ),
    );
    find0.findMode();
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find0.value, isNull);
    expect(closedCalls, 1);
    find0.dispose();
    shared.dispose();
  });

  testWidgets('a row selects on the first click; the second opens', (
    tester,
  ) async {
    var taps = 0, opens = 0;
    await tester.pumpWidget(
      _host(
        IdeRow(
          onTap: () => taps++,
          onDoubleTap: () => opens++,
          child: const Text('main.dart'),
        ),
      ),
    );
    await tester.tap(find.text('main.dart'));
    // No double-tap wait: the selection is there at once.
    expect(taps, 1);
    expect(opens, 0);
    await tester.tap(find.text('main.dart'));
    expect(opens, 1);
    expect(taps, 1);
  });
}

/// A code editor showing [shared] through its own view, like
/// CodeEditorView does.
class _Editor extends StatefulWidget {
  const _Editor(this.shared, {super.key});

  final CodeLineEditingController shared;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final EditorViewController _view = EditorViewController(widget.shared);

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CodeEditor(controller: _view);
}
