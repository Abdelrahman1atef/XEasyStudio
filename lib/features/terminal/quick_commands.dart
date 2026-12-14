import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design_system/design_system.dart';
import '../../src/workbench/ide_settings.dart';
import 'terminal_crt.dart';

/// A one-click terminal command.
class QuickCommand {
  const QuickCommand(this.label, this.command);
  final String label;
  final String command;
}

/// The commands every project gets.
const builtInQuickCommands = [
  QuickCommand('pub get', 'flutter pub get'),
  QuickCommand('clean', 'flutter clean'),
  QuickCommand('analyze', 'flutter analyze'),
  QuickCommand('test', 'flutter test'),
  QuickCommand('xcross doctor', 'xcross doctor'),
];

/// Runs [command] in the active terminal; [run] = `false` only types it.
typedef QuickCommandHandler = void Function(
  String command, {
  required bool run,
});

/// The strip of command chips under the terminal tabs: built-ins, the
/// user's own (from [IdeSettings.terminalCommands]) and "+" to add one.
/// Click runs, Shift+click types without running, right-click edits.
class QuickCommandsBar extends StatelessWidget {
  const QuickCommandsBar({
    super.key,
    required this.settings,
    required this.chrome,
    required this.onCommand,
    this.enabled = true,
  });

  final IdeSettings settings;
  final TerminalChrome chrome;
  final QuickCommandHandler onCommand;
  final bool enabled;

  void _fire(QuickCommand c) =>
      onCommand(c.command, run: !HardwareKeyboard.instance.isShiftPressed);

  Future<void> _edit(BuildContext context, [int? index]) async {
    final old = index == null ? null : settings.terminalCommands[index];
    final result = await showDialog<QuickCommand>(
      context: context,
      builder: (_) => _CommandDialog(
        initial: old == null
            ? null
            : QuickCommand(old['label']!, old['command']!),
      ),
    );
    if (result == null) return;
    final entry = {'label': result.label, 'command': result.command};
    settings.update((s) {
      final list = [...s.terminalCommands];
      if (index == null) {
        list.add(entry);
      } else {
        list[index] = entry;
      }
      s.terminalCommands = list;
    });
  }

  Future<void> _menu(BuildContext context, Offset at, int index) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(value: 'edit', child: Text('Edit')),
        PopupMenuItem(value: 'remove', child: Text('Remove')),
      ],
    );
    if (!context.mounted) return;
    if (choice == 'edit') await _edit(context, index);
    if (choice == 'remove') {
      settings.update(
        (s) => s.terminalCommands = [...s.terminalCommands]..removeAt(index),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = settings.terminalCommands;
    return Container(
      height: 30,
      color: chrome.panel,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
      child: Row(
        children: [
          Icon(Icons.bolt, size: 14, color: chrome.dim),
          const SizedBox(width: 4),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final c in builtInQuickCommands)
                  QuickCommandChip(
                    label: c.label,
                    tooltip: '${c.command}\nShift+click: type without running',
                    chrome: chrome,
                    onTap: enabled ? () => _fire(c) : null,
                  ),
                for (var i = 0; i < user.length; i++)
                  QuickCommandChip(
                    label: user[i]['label']!.isEmpty
                        ? user[i]['command']!
                        : user[i]['label']!,
                    tooltip:
                        '${user[i]['command']}\nShift+click: type without '
                        'running · right-click: edit',
                    chrome: chrome,
                    custom: true,
                    onTap: enabled
                        ? () => _fire(
                            QuickCommand(
                              user[i]['label']!,
                              user[i]['command']!,
                            ),
                          )
                        : null,
                    onSecondary: (at) => _menu(context, at, i),
                  ),
                QuickCommandChip(
                  key: const Key('quick-add'),
                  label: '+',
                  tooltip: 'Add a quick command',
                  chrome: chrome,
                  onTap: () => _edit(context),
                ),
              ],
            ),
          ),
          Tooltip(
            message: 'Ctrl+click a file or link in the terminal to open it',
            child: Icon(Icons.ads_click, size: 14, color: chrome.dim),
          ),
        ],
      ),
    );
  }
}

/// One chip: grows and glows on hover.
class QuickCommandChip extends StatefulWidget {
  const QuickCommandChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.chrome,
    required this.onTap,
    this.onSecondary,
    this.custom = false,
  });

  final String label;
  final String tooltip;
  final TerminalChrome chrome;
  final VoidCallback? onTap;
  final void Function(Offset globalPosition)? onSecondary;
  final bool custom;

  @override
  State<QuickCommandChip> createState() => _QuickCommandChipState();
}

class _QuickCommandChipState extends State<QuickCommandChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final chrome = widget.chrome;
    final motion = XMotion.of(
      XMotion.hover,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
    final active = _hover && widget.onTap != null;
    final colour = widget.custom ? chrome.link : chrome.foreground;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 500),
        child: MouseRegion(
          cursor: widget.onTap == null
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTap: widget.onTap,
            onSecondaryTapUp: widget.onSecondary == null
                ? null
                : (d) => widget.onSecondary!(d.globalPosition),
            child: AnimatedScale(
              scale: active ? 1.06 : 1,
              duration: motion,
              curve: Curves.easeOutBack,
              child: AnimatedContainer(
                duration: motion,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active
                      ? colour.withValues(alpha: 0.16)
                      : colour.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(chrome.crt ? 2 : 10),
                  border: Border.all(
                    color: colour.withValues(alpha: active ? 0.8 : 0.3),
                  ),
                  boxShadow: active ? chrome.glow(colour, strength: 0.8) : null,
                ),
                child: Text(
                  widget.label,
                  style: XType.mono.copyWith(
                    fontSize: 11.5,
                    color: widget.onTap == null
                        ? chrome.dim
                        : (active ? colour : colour.withValues(alpha: 0.85)),
                    shadows: active ? chrome.textGlow(colour) : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CommandDialog extends StatefulWidget {
  const _CommandDialog({this.initial});
  final QuickCommand? initial;

  @override
  State<_CommandDialog> createState() => _CommandDialogState();
}

class _CommandDialogState extends State<_CommandDialog> {
  late final _label = TextEditingController(text: widget.initial?.label);
  late final _command = TextEditingController(text: widget.initial?.command);

  @override
  void dispose() {
    _label.dispose();
    _command.dispose();
    super.dispose();
  }

  void _save() {
    final command = _command.text.trim();
    if (command.isEmpty) return;
    Navigator.pop(context, QuickCommand(_label.text.trim(), command));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.initial == null ? 'Add quick command' : 'Edit quick command',
    ),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('quick-label'),
            controller: _label,
            decoration: const InputDecoration(labelText: 'Label (optional)'),
          ),
          TextField(
            key: const Key('quick-command'),
            controller: _command,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Command',
              hintText: 'flutter build windows',
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('quick-save'),
        onPressed: _save,
        child: const Text('Save'),
      ),
    ],
  );
}
