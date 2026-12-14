// How the iPhone is connected to this PC: the switch in the header, next to
// the phone chip. Nothing in Studio changes the driver by itself; this is the
// one place that does, and it says what each choice means.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_events.dart' show ScreenDriverChange;
import '../../src/state/device_screen.dart';

/// The two names, used everywhere in the app.
const standardModeName = 'Standard';
const smoothModeName = 'Smooth mirror';

/// What each mode means, in one place (the menu, the confirmations).
const standardModeHint =
    "Apple's normal USB driver. Build & Run, install, logs and the iPhone's "
    'own tools work. A live screen is shown on iOS 27 and later (Apple\'s '
    'screen service).';
const smoothModeHint =
    'A fast live screen over USB (up to 60 fps) for iOS 16 to 26. While it is '
    "on, Windows' own iPhone tools cannot see the iPhone over USB, so Build & "
    'Run needs Wi-Fi sync. Windows asks for administrator permission once. Going back needs the '
    'cable unplugged and plugged in again.';
const smoothNotNeededHint =
    'Not needed: iPhones with iOS 27 and later show their screen through '
    "Apple's own service, with no driver change.";

/// The header's mode switch (Windows only: the driver is a Windows thing).
class PhoneModeSwitch extends StatelessWidget {
  const PhoneModeSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows) return const SizedBox.shrink();
    final screen = Services.of(context).deviceScreen;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: screen,
      builder: (context, _) {
        final mode = screen.phoneMode;
        final busy = screen.driverBusy;
        final applies = screen.smoothMirrorApplies;
        final label = busy
            ? 'Switching…'
            : switch (mode) {
                PhoneMode.standard => standardModeName,
                PhoneMode.smooth => smoothModeName,
                null => 'No iPhone',
              };
        final tooltip = busy
            ? 'Windows may ask for permission. Keep the cable plugged in.'
            : switch (mode) {
                PhoneMode.standard =>
                  'Connection mode: $standardModeName. $standardModeHint',
                PhoneMode.smooth =>
                  'Connection mode: $smoothModeName. $smoothModeHint',
                null => 'Plug in an iPhone to choose how it connects.',
              };
        return PopupMenuButton<PhoneMode>(
          key: const ValueKey('phone-mode-switch'),
          enabled: mode != null && !busy,
          tooltip: tooltip,
          onSelected: (next) => unawaited(_choose(context, screen, mode, next)),
          itemBuilder: (context) => [
            _item(
              context,
              PhoneMode.standard,
              standardModeName,
              standardModeHint,
              selected: mode == PhoneMode.standard,
            ),
            _item(
              context,
              PhoneMode.smooth,
              smoothModeName,
              applies ? smoothModeHint : smoothNotNeededHint,
              selected: mode == PhoneMode.smooth,
              enabled: applies || mode == PhoneMode.smooth,
            ),
          ],
          child: Chip(
            avatar: busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    mode == PhoneMode.smooth ? Icons.bolt : Icons.usb,
                    size: 16,
                    color: mode == null ? c.textMuted : c.success,
                  ),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
                const Icon(Icons.arrow_drop_down, size: 18),
              ],
            ),
          ),
        );
      },
    );
  }

  PopupMenuEntry<PhoneMode> _item(
    BuildContext context,
    PhoneMode mode,
    String name,
    String hint, {
    required bool selected,
    bool enabled = true,
  }) {
    final c = XTheme.of(context).colors;
    return PopupMenuItem<PhoneMode>(
      value: mode,
      enabled: enabled,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 24,
              child: selected
                  ? Icon(Icons.check, size: 18, color: c.success)
                  : null,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint,
                    style: TextStyle(fontSize: 12, color: c.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _choose(
    BuildContext context,
    DeviceScreenController screen,
    PhoneMode? current,
    PhoneMode next,
  ) async {
    if (next == current) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final change = next == PhoneMode.smooth
        ? await confirmSmoothMode(context, screen)
        : await confirmStandardMode(context, screen);
    if (change == null) return;
    final text = change.ok
        ? (change.replug
              ? '${change.message} Unplug the cable and plug it in again.'
              : change.message)
        : change.message;
    messenger?.showSnackBar(
      SnackBar(
        content: Text(text.trim()),
        duration: const Duration(seconds: 8),
      ),
    );
  }
}

/// Asks, then turns the Smooth mirror on for the chosen iPhone. Null when the
/// user said no.
Future<ScreenDriverChange?> confirmSmoothMode(
  BuildContext context,
  DeviceScreenController screen,
) async {
  final agreed = await showXConfirmDialog(
    context,
    title: 'Switch this iPhone to $smoothModeName?',
    message:
        '$smoothModeHint\n\nPicture only (touch goes through the touch helper '
        'over Wi-Fi). You can switch back any time.',
    confirmLabel: 'Switch to $smoothModeName',
  );
  return agreed ? screen.enableSmoothMode() : null;
}

/// Asks, then gives the chosen iPhone back to Apple's driver. Null when the
/// user said no.
Future<ScreenDriverChange?> confirmStandardMode(
  BuildContext context,
  DeviceScreenController screen,
) async {
  final agreed = await showXConfirmDialog(
    context,
    title: 'Switch this iPhone back to $standardModeName?',
    message:
        '$standardModeHint\n\nWindows asks for permission once. When it is '
        'done, unplug the iPhone\'s cable and plug it in again: the iPhone '
        'stays in its screen mode until then.',
    confirmLabel: 'Switch to $standardModeName',
  );
  return agreed ? screen.restoreAppleDriver() : null;
}
