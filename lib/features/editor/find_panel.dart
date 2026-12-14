import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';

import '../../design_system/design_system.dart';
import '../workbench/ide_widgets.dart';

/// The find / replace bar at the top of an editor (spec 044 §3.1).
class FindPanel extends StatelessWidget implements PreferredSizeWidget {
  const FindPanel({
    super.key,
    required this.controller,
    required this.readOnly,
    this.onClose,
  });

  final CodeFindController controller;
  final bool readOnly;

  /// After the bar closes (Esc or ×): the editor takes the keyboard back.
  final VoidCallback? onClose;

  void _close() {
    controller.close();
    onClose?.call();
  }

  static const _rowHeight = 34.0;

  @override
  Size get preferredSize => Size(
    double.infinity,
    controller.value == null
        ? 0
        : (controller.value!.replaceMode && !readOnly
                  ? _rowHeight * 2
                  : _rowHeight) +
              2,
  );

  @override
  Widget build(BuildContext context) {
    final value = controller.value;
    if (value == null) return const SizedBox.shrink();
    final c = XTheme.of(context).colors;
    final result = value.result;
    final count = result == null
        ? (value.searching ? '…' : '')
        : result.matches.isEmpty
        ? 'No results'
        : '${result.index + 1} of ${result.matches.length}';
    InputDecoration decoration(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      border: const OutlineInputBorder(),
    );
    // The bar sits outside the editor's shortcuts (re_editor stacks it on
    // top), so its keys are handled here: Esc closes, Shift+Enter goes back.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.enter, shift: true):
            controller.previousMatch,
      },
      child: Container(
        color: c.toolbar,
        padding: const EdgeInsets.symmetric(horizontal: XSpace.s2, vertical: 1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: _rowHeight,
              child: Row(
                children: [
                  IdeIconButton(
                    icon: value.replaceMode
                        ? Icons.expand_less
                        : Icons.expand_more,
                    tooltip: value.replaceMode
                        ? 'Hide replace'
                        : 'Show replace',
                    onPressed: readOnly ? null : controller.toggleMode,
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 260,
                    height: 28,
                    child: TextField(
                      controller: controller.findInputController,
                      focusNode: controller.findInputFocusNode,
                      style: XType.mono.copyWith(color: c.textPrimary),
                      decoration: decoration('Find'),
                      onSubmitted: (_) => controller.nextMatch(),
                    ),
                  ),
                  IdeIconButton(
                    icon: Icons.text_fields,
                    tooltip: 'Match case',
                    active: value.option.caseSensitive,
                    onPressed: controller.toggleCaseSensitive,
                  ),
                  IdeIconButton(
                    icon: Icons.data_array,
                    tooltip: 'Regular expression',
                    active: value.option.regex,
                    onPressed: controller.toggleRegex,
                  ),
                  const SizedBox(width: XSpace.s2),
                  Text(
                    count,
                    style: XType.statusMeta.copyWith(color: c.textMuted),
                  ),
                  const SizedBox(width: XSpace.s2),
                  IdeIconButton(
                    icon: Icons.arrow_upward,
                    tooltip: 'Previous (Shift+Enter)',
                    onPressed: controller.previousMatch,
                  ),
                  IdeIconButton(
                    icon: Icons.arrow_downward,
                    tooltip: 'Next (Enter)',
                    onPressed: controller.nextMatch,
                  ),
                  const Spacer(),
                  IdeIconButton(
                    icon: Icons.close,
                    tooltip: 'Close (Esc)',
                    onPressed: _close,
                  ),
                ],
              ),
            ),
            if (value.replaceMode && !readOnly)
              SizedBox(
                height: _rowHeight,
                child: Row(
                  children: [
                    const SizedBox(width: 32),
                    SizedBox(
                      width: 260,
                      height: 28,
                      child: TextField(
                        controller: controller.replaceInputController,
                        focusNode: controller.replaceInputFocusNode,
                        style: XType.mono.copyWith(color: c.textPrimary),
                        decoration: decoration('Replace'),
                        onSubmitted: (_) => controller.replaceMatch(),
                      ),
                    ),
                    const SizedBox(width: XSpace.s2),
                    TextButton(
                      onPressed: controller.replaceMatch,
                      child: const Text('Replace'),
                    ),
                    TextButton(
                      onPressed: controller.replaceAllMatches,
                      child: const Text('Replace all'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
