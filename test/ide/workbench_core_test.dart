import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/workbench/actions.dart';
import 'package:xeasy_studio/src/workbench/fuzzy.dart';
import 'package:xeasy_studio/src/workbench/ide_settings.dart';
import 'package:xeasy_studio/src/workbench/layout_state.dart';

void main() {
  group('ShortcutSpec', () {
    test('parses and prints chords', () {
      final spec = ShortcutSpec.parse('Ctrl+Shift+A')!;
      expect(spec.key, LogicalKeyboardKey.keyA);
      expect(spec.control && spec.shift && !spec.alt, isTrue);
      expect(spec.label, 'Ctrl+Shift+A');
      expect(ShortcutSpec.parse('Alt+F7')!.label, 'Alt+F7');
      expect(ShortcutSpec.parse('Ctrl+\\')!.key, LogicalKeyboardKey.backslash);
      expect(
        ShortcutSpec.parse('Ctrl+Alt+Left')!.key,
        LogicalKeyboardKey.arrowLeft,
      );
    });

    test('Shift Shift and bad text', () {
      expect(ShortcutSpec.parse('Shift Shift'), ShortcutSpec.shiftShift);
      expect(ShortcutSpec.parse(''), isNull);
      expect(ShortcutSpec.parse('Hyper+A'), isNull);
      expect(ShortcutSpec.parse('Ctrl+'), isNull);
    });

    test('matches only the exact modifiers', () {
      final spec = ShortcutSpec.parse('Ctrl+B')!;
      expect(
        spec.matches(
          LogicalKeyboardKey.keyB,
          control: true,
          shift: false,
          alt: false,
          meta: false,
        ),
        isTrue,
      );
      expect(
        spec.matches(
          LogicalKeyboardKey.keyB,
          control: true,
          shift: true,
          alt: false,
          meta: false,
        ),
        isFalse,
      );
    });
  });

  group('Keymap', () {
    test('Android Studio defaults (D4)', () {
      final keymap = Keymap(KeymapPreset.androidStudio);
      expect(keymap.labelOf(IdeActionIds.commit), 'Ctrl+K');
      expect(keymap.doubleShiftAction, IdeActionIds.searchEverywhere);
      expect(
        keymap.actionForKey(
          LogicalKeyboardKey.keyB,
          control: true,
          shift: false,
          alt: false,
          meta: false,
        ),
        IdeActionIds.goToDefinition,
      );
      expect(keymap.conflicts, isEmpty, reason: 'the preset has no clashes');
    });

    test('VS Code preset has no clashes', () {
      expect(Keymap(KeymapPreset.vsCode).conflicts, isEmpty);
    });

    test('user changes override and report conflicts', () {
      final keymap = Keymap(KeymapPreset.androidStudio, {
        IdeActionIds.commit: '',
        IdeActionIds.push: 'Ctrl+B',
      });
      expect(keymap.labelOf(IdeActionIds.commit), isNull);
      expect(keymap.conflicts.keys.single.label, 'Ctrl+B');
    });
  });

  group('ActionRegistry', () {
    test('a disabled action does not run', () async {
      var ran = 0;
      String? reason = 'Open a project first.';
      final registry = ActionRegistry()
        ..register(
          IdeAction(
            id: 'x',
            title: 'X',
            run: () => ran++,
            disabledReason: () => reason,
          ),
        );
      expect(await registry.perform('x'), isFalse);
      reason = null;
      expect(await registry.perform('x'), isTrue);
      expect(ran, 1);
      expect(await registry.perform('missing'), isFalse);
    });
  });

  group('fuzzy', () {
    test('matches in order and ranks word starts and file names', () {
      expect(fuzzyMatch('hp', 'home_page.dart'), isNotNull);
      expect(fuzzyMatch('xz', 'home_page.dart'), isNull);
      final ranked = fuzzyRank('main', [
        'lib/src/domain/remaining_items.dart',
        'lib/main.dart',
        'test/main_test.dart',
      ], (s) => s);
      expect(ranked.first, 'lib/main.dart');
      final camel = fuzzyRank('HP', [
        'lib/help.dart',
        'lib/HomePage.dart',
      ], (s) => s);
      expect(camel.first, 'lib/HomePage.dart');
    });
  });

  group('WorkbenchLayout', () {
    test('toggle, move, resize and round-trip', () {
      final layout = WorkbenchLayout();
      expect(layout.activeOn(ToolWindowSide.left), 'project');
      layout.toggle('project', ToolWindowSide.left);
      expect(layout.activeOn(ToolWindowSide.left), isNull);
      layout.move('git', ToolWindowSide.bottom, ToolWindowSide.right);
      expect(layout.sideOf('git', ToolWindowSide.bottom), ToolWindowSide.right);
      layout.resize(ToolWindowSide.left, 99999);
      expect(
        layout.sizeOf(ToolWindowSide.left),
        WorkbenchLayout.maxSize[ToolWindowSide.left],
      );
      final restored = WorkbenchLayout.fromJson(
        jsonDecode(jsonEncode(layout.toJson())),
      );
      expect(restored.activeOn(ToolWindowSide.right), 'git');
      expect(
        restored.sideOf('git', ToolWindowSide.bottom),
        ToolWindowSide.right,
      );
    });

    test('malformed json falls back to defaults', () {
      final layout = WorkbenchLayout.fromJson({
        'sizes': {'left': 'wide', 'bottom': double.nan},
        'active': 5,
      });
      expect(layout.sizeOf(ToolWindowSide.left), 280);
    });
  });

  group('IdeSettings', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ide_settings'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('saves, reloads and ignores wrong types', () async {
      final settings = await IdeSettings.load(dir.path);
      expect(
        settings.layout,
        WindowLayout.classic,
        reason: 'classic pages are the default; the IDE workbench is opt-in',
      );
      settings
        ..rememberProject(r'C:\a\one')
        ..rememberProject(r'C:\a\two')
        ..rememberProject(r'c:\A\one')
        ..trust(r'C:\a\one')
        ..update((s) => s.keymap = KeymapPreset.vsCode);
      await settings.save();
      final again = await IdeSettings.load(dir.path);
      expect(again.recentProjects, [r'c:\A\one', r'C:\a\two']);
      expect(again.isTrusted(r'c:\a\ONE'), isTrue);
      expect(again.keymap, KeymapPreset.vsCode);

      File(p.join(dir.path, 'ide-settings.json')).writeAsStringSync(
        jsonEncode({
          'autoSave': 'yes',
          'editorFontSize': 1000,
          'recentProjects': [1, 'x'],
        }),
      );
      final broken = await IdeSettings.load(dir.path);
      expect(broken.autoSave, isTrue);
      expect(broken.editorFontSize, 32);
      expect(broken.recentProjects, ['x']);
    });
  });
}
