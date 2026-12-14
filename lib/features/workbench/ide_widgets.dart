import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';

/// Small building blocks of the IDE window (spec 044 §1). They use the
/// Studio tokens only, so both themes work.

/// A compact square icon button for toolbars and panel headers.
class IdeIconButton extends StatelessWidget {
  const IdeIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.color,
    this.size = 28,
    this.iconSize = 16,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final Color? color;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(XRadius.sm),
          hoverColor: c.surfaceHover,
          focusColor: c.focus.withValues(alpha: 0.28),
          highlightColor: c.selection.withValues(alpha: 0.4),
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? c.surfaceHover : null,
              borderRadius: BorderRadius.circular(XRadius.sm),
            ),
            child: Icon(
              icon,
              size: iconSize,
              color: onPressed == null
                  ? c.textMuted.withValues(alpha: 0.5)
                  : (color ?? (active ? c.textPrimary : c.textSecondary)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The title row of a tool window.
class PanelHeader extends StatelessWidget {
  const PanelHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.leading,
  });

  final String title;
  final List<Widget> actions;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Container(
      height: 32,
      padding: const EdgeInsets.only(left: XSpace.s3, right: XSpace.s1),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          ?leading,
          Expanded(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: XType.panelHeading.copyWith(color: c.textPrimary),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// A one-line list row with hover and selection.
class IdeRow extends StatelessWidget {
  const IdeRow({
    super.key,
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.onSecondaryTap,
    this.selected = false,
    this.height = 24,
    this.indent = 0,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final void Function(Offset globalPosition)? onSecondaryTap;
  final bool selected;
  final double height;
  final double indent;

  // The row clicked last and when, to tell a double click.
  static Element? _lastRow;
  static DateTime _lastAt = DateTime(0);

  /// A click selects at once (a double-tap recognizer would wait 300 ms
  /// first); a second click on the same row soon after is the double click.
  void _tap(BuildContext context) {
    final now = DateTime.now();
    final second =
        onDoubleTap != null &&
        identical(_lastRow, context) &&
        now.difference(_lastAt) < const Duration(milliseconds: 400);
    _lastRow = second ? null : context as Element;
    _lastAt = now;
    if (second) {
      onDoubleTap!();
    } else {
      onTap?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return GestureDetector(
      onSecondaryTapUp: onSecondaryTap == null
          ? null
          : (d) => onSecondaryTap!(d.globalPosition),
      child: InkWell(
        onTap: onTap == null && onDoubleTap == null
            ? null
            : () => _tap(context),
        hoverColor: c.surfaceHover,
        focusColor: c.focus.withValues(alpha: 0.22),
        child: Container(
          height: height,
          color: selected ? c.selection : null,
          padding: EdgeInsets.only(left: XSpace.s2 + indent, right: XSpace.s2),
          alignment: Alignment.centerLeft,
          child: DefaultTextStyle.merge(
            style: XType.treeRow.copyWith(
              color: selected ? c.onSelection : c.textPrimary,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A centred hint for empty panels.
class PanelHint extends StatelessWidget {
  const PanelHint(this.text, {super.key, this.action, this.icon});

  final String text;
  final Widget? action;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(XSpace.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 28, color: c.textMuted),
              const SizedBox(height: XSpace.s2),
            ],
            Text(
              text,
              textAlign: TextAlign.center,
              style: XType.support.copyWith(color: c.textMuted),
            ),
            if (action != null) ...[const SizedBox(height: XSpace.s3), action!],
          ],
        ),
      ),
    );
  }
}

/// A drag handle that resizes a panel.
class Splitter extends StatelessWidget {
  const Splitter({
    super.key,
    required this.axis,
    required this.onDrag,
    this.onDragEnd,
  });

  /// [Axis.horizontal]: a vertical bar dragged left/right.
  final Axis axis;
  final ValueChanged<double> onDrag;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final horizontal = axis == Axis.horizontal;
    return MouseRegion(
      cursor: horizontal
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: horizontal ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: horizontal ? null : (d) => onDrag(d.delta.dy),
        onHorizontalDragEnd: horizontal ? (_) => onDragEnd?.call() : null,
        onVerticalDragEnd: horizontal ? null : (_) => onDragEnd?.call(),
        child: SizedBox(
          width: horizontal ? 5 : double.infinity,
          height: horizontal ? double.infinity : 5,
          child: Center(
            child: Container(
              width: horizontal ? 1 : double.infinity,
              height: horizontal ? double.infinity : 1,
              color: c.border,
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for one line of text. Returns `null` when cancelled.
Future<String?> showTextPrompt(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String okLabel = 'OK',
  String? Function(String value)? validate,
  String? hint,
  bool selectBaseName = false,
}) {
  final controller = TextEditingController(text: initial);
  if (selectBaseName && initial.contains('.')) {
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: initial.lastIndexOf('.'),
    );
  } else {
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: initial.length,
    );
  }
  String? error;
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          final value = controller.text;
          final problem = validate?.call(value);
          if (problem != null) {
            setState(() => error = problem);
            return;
          }
          Navigator.of(context).pop(value);
        }

        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: label,
                hintText: hint,
                errorText: error,
              ),
              onSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: Text(okLabel)),
          ],
        );
      },
    ),
  ).whenComplete(() => disposeAfterClose([controller]));
}

/// "Save changes to X?": true = save, false = don't save, null = cancel.
Future<bool?> showSaveChangesDialog(BuildContext context, String name) =>
    showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save changes?'),
        content: Text('$name has changes that are not saved.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text("Don't save"),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

/// A short notice at the bottom of the window.
void showIdeNotice(
  BuildContext context,
  String text, {
  SnackBarAction? action,
}) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(
      content: Text(text),
      action: action,
      duration: const Duration(seconds: 5),
    ),
  );
}

/// Shows a context menu of [items] at [position].
Future<T?> showIdeMenu<T>(
  BuildContext context,
  Offset position,
  List<PopupMenuEntry<T>> items,
) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromRect(
      position & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: items,
  );
}

/// A menu row with an optional shortcut label.
PopupMenuItem<T> ideMenuItem<T>(
  T value,
  String label, {
  IconData? icon,
  String? shortcut,
  bool enabled = true,
  bool destructive = false,
}) => PopupMenuItem<T>(
  value: value,
  enabled: enabled,
  height: 32,
  child: Builder(
    builder: (context) {
      final c = XTheme.of(context).colors;
      return Row(
        children: [
          SizedBox(
            width: 24,
            child: icon == null
                ? null
                : Icon(
                    icon,
                    size: 16,
                    color: destructive ? c.error : c.textSecondary,
                  ),
          ),
          Expanded(
            child: Text(
              label,
              style: XType.body.copyWith(color: destructive ? c.error : null),
            ),
          ),
          if (shortcut != null)
            Padding(
              padding: const EdgeInsets.only(left: XSpace.s4),
              child: Text(
                shortcut,
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
            ),
        ],
      );
    },
  ),
);

/// Copies [text] and says so.
void copyWithNotice(
  BuildContext context,
  String text, [
  String what = 'Copied',
]) {
  Clipboard.setData(ClipboardData(text: text));
  showIdeNotice(context, what);
}

/// Passes [source]'s notifications on after the current frame. For
/// listeners of objects that notify during build or layout (the editor
/// controller does when an editor is created).
class DeferredListenable extends ChangeNotifier {
  DeferredListenable(this.source) {
    source.addListener(_onChange);
  }

  final Listenable source;
  bool _scheduled = false;
  bool _disposed = false;

  void _onChange() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        if (!_disposed) notifyListeners();
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    source.removeListener(_onChange);
    super.dispose();
  }
}

/// Runs action [id], or says why it cannot run now (a disabled action
/// still answers a click, as in Android Studio).
Future<void> runIdeAction(BuildContext context, String id) async {
  final registry = Services.of(context).ide.actions;
  final action = registry[id];
  if (action == null) return;
  final reason = action.whyDisabled;
  if (reason != null) {
    showIdeNotice(context, reason);
    return;
  }
  await action.run();
}

/// Disposes [controllers] once a dialog has finished closing: the dialog
/// still builds its fields during the closing animation, so disposing them
/// when its future completes would use them after disposal.
void disposeAfterClose(List<ChangeNotifier> controllers) {
  Future<void>.delayed(const Duration(milliseconds: 800), () {
    for (final c in controllers) {
      c.dispose();
    }
  });
}
