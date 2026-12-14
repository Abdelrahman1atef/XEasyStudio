import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/state/device_screen.dart';
import '../../src/state/job.dart';
import 'iphone_frames.dart';
import 'phone_mode_switch.dart';

/// Builds the live picture for a viewer URL (WebView2 in the app; a stand-in
/// in widget tests).
typedef ScreenViewBuilder = Widget Function(
  BuildContext context,
  String viewerUrl,
);

/// Shows the Device screen: the side panel (the classic layout's dock; the
/// IDE layout opens its tool window, or the pop-out window with no project).
void showDeviceScreen(BuildContext context) =>
    Services.of(context).deviceScreen.panelOpen.value = true;

/// The classic layout's right-side dock (Android Studio's Running Devices
/// style): [child] is the page; the Device screen sits beside it while
/// `panelOpen` is on, and its width follows a drag on its left edge.
class DeviceScreenDock extends StatefulWidget {
  const DeviceScreenDock({super.key, required this.child});

  /// The page keeps at least this width beside the docked screen.
  static const double minPageWidth = 600;

  static const double minPanelWidth = 320;

  final Widget child;

  @override
  State<DeviceScreenDock> createState() => _DeviceScreenDockState();
}

class _DeviceScreenDockState extends State<DeviceScreenDock> {
  double _width = 400;

  @override
  Widget build(BuildContext context) {
    final screen = Services.of(context).deviceScreen;
    final colors = XTheme.of(context).colors;
    return ListenableBuilder(
      // Open/close and pop-out (the page itself is cached in [child]).
      listenable: Listenable.merge([screen.panelOpen, screen]),
      child: widget.child,
      builder: (context, child) => LayoutBuilder(
        builder: (context, box) {
          // Never squeeze the page below a usable width: a narrow window shows
          // the page only (the screen can still pop out into its own window).
          // Popped out: the screen is in its own window, nothing docked here.
          final room = box.maxWidth - DeviceScreenDock.minPageWidth;
          final show =
              screen.panelOpen.value &&
              !screen.poppedOut &&
              room >= DeviceScreenDock.minPanelWidth;
          final width = _width.clamp(
            DeviceScreenDock.minPanelWidth,
            show ? room : _width,
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: child!),
              if (show) ...[
                MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (d) => setState(
                      () => _width = (_width - d.delta.dx).clamp(
                        DeviceScreenDock.minPanelWidth,
                        760.0,
                      ),
                    ),
                    child: Container(width: 5, color: colors.border),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: DeviceScreenPanel(
                    onClose: () => screen.panelOpen.value = false,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// The pop-out window's whole app (`--device-screen`): the panel filling the
/// window. Closing the window, or "Dock back", stops the stream first.
class DeviceScreenWindowApp extends StatefulWidget {
  const DeviceScreenWindowApp({
    super.key,
    required this.controller,
    required this.theme,
    required this.darkTheme,
    required this.themeMode,
  });

  final DeviceScreenController controller;
  final ThemeData theme;
  final ThemeData darkTheme;
  final ThemeMode themeMode;

  @override
  State<DeviceScreenWindowApp> createState() => _DeviceScreenWindowAppState();
}

class _DeviceScreenWindowAppState extends State<DeviceScreenWindowApp> {
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onExitRequested: () async {
      await widget.controller.stop();
      return AppExitResponse.exit;
    },
  );

  @override
  void initState() {
    super.initState();
    _lifecycle; // create the listener
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _dockBack() async {
    await widget.controller.stop();
    exit(0);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'iPhone screen',
    theme: widget.theme,
    darkTheme: widget.darkTheme,
    themeMode: widget.themeMode,
    home: Scaffold(
      body: DeviceScreenPanel(
        controller: widget.controller,
        windowMode: true,
        onDockBack: () => unawaited(_dockBack()),
      ),
    ),
  );
}

/// Feature 048: the Device screen panel. The engine does all iPhone work;
/// this only shows the picture inside a per-model frame and says what is
/// happening. Visible = streaming; hidden = stopped (saves power).
///
/// Docked as a side panel, or [windowMode] in the pop-out window (Android
/// Studio's Running Devices does the same).
class DeviceScreenPanel extends StatefulWidget {
  const DeviceScreenPanel({
    super.key,
    this.viewBuilder,
    this.controller,
    this.windowMode = false,
    this.onClose,
    this.onDockBack,
  });

  final ScreenViewBuilder? viewBuilder;

  /// The controller to use; by default the app's (`Services.deviceScreen`).
  final DeviceScreenController? controller;

  /// This panel fills the pop-out window.
  final bool windowMode;

  /// Shows a close button (the classic layout's dock).
  final VoidCallback? onClose;

  /// In [windowMode]: put the screen back into the main window.
  final VoidCallback? onDockBack;

  @override
  State<DeviceScreenPanel> createState() => _DeviceScreenPanelState();
}

class _DeviceScreenPanelState extends State<DeviceScreenPanel> {
  DeviceScreenController? _screen;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screen = widget.controller ?? Services.of(context).deviceScreen;
    if (!identical(screen, _screen)) {
      final previous = _screen;
      _screen = screen;
      // Not during build: the controller notifies, and widgets above this one
      // (the dock, the top bar) listen to it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        previous?.setVisible(false);
        if (mounted && identical(_screen, screen)) screen.setVisible(true);
      });
    }
  }

  @override
  void dispose() {
    final screen = _screen;
    // After this frame: the tree is being finalized now.
    if (screen != null) scheduleMicrotask(() => screen.setVisible(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = _screen!;
    final colors = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: screen,
      builder: (context, _) {
        final ready = screen.ready;
        final live = screen.phase == ScreenPhase.live && ready != null;
        final pictureSize = live && ready.width > 0
            ? Size(ready.width / 3, ready.height / 3)
            : const Size(375, 812);
        final spec = frameFor(
          screen.productType,
          aspect: pictureSize.width / pictureSize.height,
        );
        final name = modelName(screen.productType) ?? 'iPhone';
        return ColoredBox(
          color: colors.inspector,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                name: name,
                screen: screen,
                windowMode: widget.windowMode,
                onClose: widget.onClose,
                onDockBack: widget.onDockBack,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final l = layoutIphone(spec, pictureSize, box.biggest);
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            painter: IphoneBodyPainter(
                              spec: spec,
                              frame: l.frame,
                              scale: l.scale,
                            ),
                          ),
                        ),
                        Positioned.fromRect(
                          rect: l.screen,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              spec.screenRadius * l.scale,
                            ),
                            child: ColoredBox(
                              color: Colors.black,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (screen.poppedOut && !widget.windowMode)
                                    _PoppedOut(screen: screen)
                                  else if (live)
                                    (widget.viewBuilder ?? _webview)(
                                      context,
                                      ready.viewer,
                                    )
                                  else
                                    _Message(screen: screen),
                                  // Drawn over the picture, but never catches
                                  // clicks meant for the screen or buttons.
                                  IgnorePointer(
                                    child: CustomPaint(
                                      painter: IphoneCutPainter(
                                        spec: spec,
                                        scale: l.scale,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              // Below the picture, never on it: the picture is a native view
              // that would cover anything drawn over it.
              if (live && !(screen.poppedOut && !widget.windowMode))
                _TouchHint(screen: screen),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  XSpace.s3,
                  0,
                  XSpace.s3,
                  XSpace.s3,
                ),
                child: Text(
                  'The picture stays on this PC.',
                  style: XType.support.copyWith(color: colors.textMuted),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _webview(BuildContext context, String url) =>
      _WebScreenView(url: url, hevc: _screen?.ready?.codec == 'hevc');
}

class _Header extends StatelessWidget {
  const _Header({
    required this.name,
    required this.screen,
    required this.windowMode,
    this.onClose,
    this.onDockBack,
  });

  final bool windowMode;
  final VoidCallback? onClose;
  final VoidCallback? onDockBack;

  final String name;
  final DeviceScreenController screen;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    final live = screen.phase == ScreenPhase.live;
    final method = switch (screen.ready?.method) {
      'quicktime' => 'Smooth',
      'coredevice' => 'Apple screen',
      'screenshot' => 'Basic',
      _ => '',
    };
    final status = switch (screen.phase) {
      ScreenPhase.live => [
        'Live',
        if (screen.fps > 0) '${screen.fps.toStringAsFixed(0)} fps',
        if (method.isNotEmpty) method,
        switch (screen.touch) {
          _ when screen.ready?.touch ?? false => 'Touch on',
          ScreenTouchStatus.on when screen.touchFast => 'Touch on (fast)',
          ScreenTouchStatus.on => 'Touch on',
          ScreenTouchStatus.starting => 'Starting touch…',
          ScreenTouchStatus.unavailable
              when screen.touchReason == 'not_installed' =>
            'Picture only (touch not set up)',
          _ => 'Picture only',
        },
      ].join(' · '),
      ScreenPhase.starting || ScreenPhase.preparing => 'Connecting',
      ScreenPhase.reconnecting => 'Waiting for the iPhone',
      ScreenPhase.ended => 'Stopped',
      ScreenPhase.idle => 'Off',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        XSpace.s3,
        XSpace.s3,
        XSpace.s3,
        XSpace.s2,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: XType.card),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: live ? colors.success : colors.textMuted,
                      ),
                    ),
                    const SizedBox(width: XSpace.s2),
                    Flexible(
                      child: Tooltip(
                        message: switch (screen.touch) {
                          ScreenTouchStatus.on =>
                            'Click = tap, drag = swipe, hold = long press',
                          ScreenTouchStatus.unavailable => screen.touchMessage,
                          _ => '',
                        },
                        child: Text(
                          status,
                          style: XType.support.copyWith(
                            color: colors.textSecondary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (screen.touch == ScreenTouchStatus.on &&
              (!screen.poppedOut || windowMode))
            _HeaderButton(
              tooltip: 'Home',
              icon: Icons.radio_button_unchecked,
              onPressed: () => unawaited(screen.pressHome()),
            ),
          if (screen.touch == ScreenTouchStatus.on &&
              (!screen.poppedOut || windowMode))
            _HeaderButton(
              tooltip: screen.canOpenAppSwitcher
                  ? 'App switcher'
                  : 'App switcher: not available on iOS 16 to 26. iOS only '
                        'lets the system itself do the swipe up that opens it '
                        '(tested on an iPhone X). Available on iOS 27 and later.',
              icon: Icons.view_carousel_outlined,
              onPressed: screen.canOpenAppSwitcher
                  ? () => unawaited(screen.openAppSwitcher())
                  : null,
            ),
          if (!screen.poppedOut || windowMode)
            _HeaderButton(
              tooltip: screen.running
                  ? 'Stop the live screen'
                  : 'Start the live screen',
              icon: screen.running
                  ? Icons.stop_circle_outlined
                  : Icons.play_circle_outline,
              onPressed: () =>
                  screen.running ? unawaited(screen.stop()) : screen.start(),
            ),
          if (!windowMode && screen.windows != null && !screen.poppedOut)
            _HeaderButton(
              tooltip: 'Open in its own window',
              icon: Icons.open_in_new,
              onPressed: () => unawaited(screen.popOut()),
            ),
          if (windowMode && onDockBack != null)
            _HeaderButton(
              tooltip: 'Dock back into the main window',
              icon: Icons.vertical_split_outlined,
              onPressed: onDockBack!,
            ),
          if (Platform.isWindows)
            PopupMenuButton<String>(
              tooltip: 'More',
              enabled: !screen.driverBusy,
              icon: const Icon(Icons.more_vert),
              onSelected: (value) {
                if (value == 'smooth') {
                  unawaited(confirmSmoothMode(context, screen));
                } else if (value == 'restore') {
                  unawaited(screen.restoreAppleDriver());
                }
              },
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: 'smooth',
                  child: Text('Switch to Smooth mirror'),
                ),
                PopupMenuItem(
                  value: 'restore',
                  child: Text('Switch to Standard (for Build & Run)'),
                ),
              ],
            ),
          if (onClose != null)
            _HeaderButton(
              tooltip: 'Hide the Device screen',
              icon: Icons.close,
              onPressed: onClose!,
            ),
        ],
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;

  /// Null: shown greyed out, with [tooltip] saying why.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    iconSize: 20,
    icon: Icon(icon),
    onPressed: onPressed,
  );
}

/// The screen is in its own window: say so, with a way back.
class _PoppedOut extends StatelessWidget {
  const _PoppedOut({required this.screen});

  final DeviceScreenController screen;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(XSpace.s4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.open_in_new, color: Colors.white54, size: 28),
          const SizedBox(height: XSpace.s3),
          Text(
            'Shown in its own window',
            textAlign: TextAlign.center,
            style: XType.card.copyWith(color: Colors.white),
          ),
          const SizedBox(height: XSpace.s4),
          XButton(
            label: 'Bring it back here',
            icon: Icons.vertical_split_outlined,
            variant: XButtonVariant.secondary,
            onPressed: () => unawaited(screen.dockBack()),
          ),
        ],
      ),
    ),
  );
}

/// One message, one action (spec 048 `user-facing.md` 1.5).
class _Message extends StatelessWidget {
  const _Message({required this.screen});

  final DeviceScreenController screen;

  @override
  Widget build(BuildContext context) {
    final (title, body) = _text(screen);
    final busy =
        screen.driverBusy ||
        screen.phase == ScreenPhase.starting ||
        screen.phase == ScreenPhase.preparing;
    final needsSmooth =
        !screen.driverBusy &&
        screen.phase == ScreenPhase.reconnecting &&
        screen.lastEnd?.reason == 'driver_needed' &&
        !(screen.lastDriverChange?.replug ?? false);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(XSpace.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            else
              const Icon(Icons.phone_iphone, color: Colors.white54, size: 28),
            const SizedBox(height: XSpace.s3),
            Text(
              title,
              textAlign: TextAlign.center,
              style: XType.card.copyWith(color: Colors.white),
            ),
            if (body.isNotEmpty) ...[
              const SizedBox(height: XSpace.s2),
              Text(
                body,
                textAlign: TextAlign.center,
                style: XType.support.copyWith(color: Colors.white70),
              ),
            ],
            if (needsSmooth) ...[
              const SizedBox(height: XSpace.s4),
              XButton(
                label: 'Switch to Smooth mirror',
                icon: Icons.bolt,
                onPressed: () => unawaited(confirmSmoothMode(context, screen)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The Smooth mode permission screen (spec 048 `user-facing.md` 1.3); runs
/// the switch when the user agrees.
/// What the developer needs to know (and can do) about touch: starting,
/// not installed (install it), or not starting (what to check on the iPhone).
class _TouchHint extends StatelessWidget {
  const _TouchHint({required this.screen});

  final DeviceScreenController screen;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    final setup = screen.lastTouchSetup;
    final job = screen.touchSetupJob;
    if (screen.touchSetupBusy && job != null) {
      return _HintCard(
        icon: Icons.downloading,
        title: 'Installing the touch helper…',
        body:
            '${screen.touchSetupDetail}. If Apple asks for a code, type it '
            'in the console below.',
        busy: true,
        footer: _SetupOutput(job: job),
      );
    }
    if (setup != null && !setup.ok) {
      return _HintCard(
        icon: Icons.error_outline,
        iconColor: colors.warning,
        title: 'The touch helper was not installed',
        body: setup.message,
        actions: [
          (
            'Try again',
            () => unawaited(confirmTouchHelperInstall(context, screen)),
          ),
        ],
      );
    }
    if (screen.ready?.touch ?? false) return const SizedBox.shrink();
    return switch (screen.touch) {
      ScreenTouchStatus.starting => const _HintCard(
        icon: Icons.touch_app_outlined,
        title: 'Starting the touch helper on the iPhone…',
        body:
            'Studio opens the touch helper on the iPhone by itself (about '
            '15 s). Keep the iPhone unlocked.',
        busy: true,
      ),
      ScreenTouchStatus.unavailable
          when screen.touchReason == 'not_installed' =>
        _HintCard(
          icon: Icons.touch_app_outlined,
          title: 'Touch needs the touch helper on the iPhone',
          body:
              'Studio taps and swipes through a small helper app on the '
              'iPhone. Install it once: Studio builds it on this PC and signs '
              'it with your Apple account.',
          actions: [
            (
              'Install touch helper',
              () => unawaited(confirmTouchHelperInstall(context, screen)),
            ),
          ],
        ),
      ScreenTouchStatus.unavailable => _HintCard(
        icon: Icons.touch_app_outlined,
        iconColor: colors.warning,
        title: 'The touch helper did not start',
        body: [
          if (screen.touchMessage.isNotEmpty) screen.touchMessage,
          'Check on the iPhone:',
          '1. It is unlocked.',
          '2. Developer Mode is on: Settings > Privacy & Security > Developer '
              'Mode.',
          '3. Your Apple account is trusted (if the iPhone says "Untrusted '
              'Developer"): Settings > General > VPN & Device Management > '
              'your Apple account > Trust.',
          '4. It is on the same Wi-Fi as this PC.',
          'No need to open the touch helper yourself: Studio starts it.',
        ].join('\n'),
        actions: [
          ('Try again', () => unawaited(screen.restartTouch())),
          (
            'Reinstall',
            () => unawaited(confirmTouchHelperInstall(context, screen)),
          ),
        ],
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

/// The last lines of the install, small (the full log is in the console).
class _SetupOutput extends StatelessWidget {
  const _SetupOutput({required this.job});

  final Job job;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: job,
      builder: (context, _) {
        final last = [
          for (final line in job.lines)
            if (line.text.trim().isNotEmpty && !line.text.startsWith('{'))
              line.text.trim(),
        ];
        if (last.isEmpty) return const SizedBox.shrink();
        return Text(
          last.skip(last.length > 4 ? last.length - 4 : 0).join('\n'),
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: XType.mono.copyWith(fontSize: 11, color: colors.textMuted),
        );
      },
    );
  }
}

class _HintCard extends StatelessWidget {
  const _HintCard({
    required this.icon,
    required this.title,
    required this.body,
    this.iconColor,
    this.busy = false,
    this.actions = const [],
    this.footer,
  });

  final IconData icon;
  final Color? iconColor;
  final String title;
  final String body;
  final bool busy;
  final List<(String, VoidCallback)> actions;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    return Padding(
      key: const Key('touch-hint'),
      padding: const EdgeInsets.fromLTRB(XSpace.s3, XSpace.s2, XSpace.s3, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(XSpace.s3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (busy)
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(icon, size: 18, color: iconColor ?? colors.primary),
                  const SizedBox(width: XSpace.s2),
                  Expanded(child: Text(title, style: XType.card)),
                ],
              ),
              const SizedBox(height: XSpace.s1),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 170),
                child: SingleChildScrollView(
                  child: SelectableText(
                    body,
                    style: XType.support.copyWith(color: colors.textSecondary),
                  ),
                ),
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: XSpace.s2),
                Wrap(
                  spacing: XSpace.s2,
                  runSpacing: XSpace.s1,
                  children: [
                    for (final (i, (label, onPressed)) in actions.indexed)
                      XButton(
                        label: label,
                        variant: i == 0
                            ? XButtonVariant.primary
                            : XButtonVariant.secondary,
                        onPressed: onPressed,
                      ),
                  ],
                ),
              ],
              if (footer case final footer?) ...[
                const SizedBox(height: XSpace.s2),
                footer,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks before installing the touch helper (it is signed with the user's
/// Apple account and shows up on the iPhone).
Future<void> confirmTouchHelperInstall(
  BuildContext context,
  DeviceScreenController screen,
) async {
  final agreed = await showXConfirmDialog(
    context,
    title: 'Install the touch helper on this iPhone?',
    message:
        'Studio builds its touch helper on this PC (with the iOS tools used '
        'for app builds; if they are missing it uses WebDriverAgent, a little '
        'slower), signs it with your Apple account and installs it on the '
        'iPhone, where it shows as "WebDriverAgentRunner-Runner". Studio opens '
        'it by itself when you use the live screen. With a free Apple '
        'account, install it again each week.',
    confirmLabel: 'Install',
  );
  if (agreed) await screen.installTouchHelper();
}

(String, String) _text(DeviceScreenController s) {
  final reason = s.lastEnd?.reason;
  final change = s.lastDriverChange;
  if (s.driverBusy) {
    return (
      'Switching the USB driver…',
      'Windows asks for permission. Nothing else changes on your PC.',
    );
  }
  if (change != null && change.replug) {
    return (
      'Unplug the iPhone and plug it in again',
      'This finishes the switch.',
    );
  }
  if (change != null && !change.ok && s.phase != ScreenPhase.live) {
    return (
      change.rolledBack ? 'Nothing was changed' : 'Smooth mirror is not on',
      change.message,
    );
  }
  return switch (s.phase) {
    ScreenPhase.idle when s.targetUdid == null => (
      'Connect your iPhone',
      'Plug it in with a USB cable. Its screen shows here by itself.',
    ),
    ScreenPhase.idle => (
      'Live screen is off',
      'Press play to show the iPhone screen.',
    ),
    ScreenPhase.starting => ('Connecting to the iPhone…', ''),
    ScreenPhase.preparing => ('Getting the picture ready…', s.preparing),
    ScreenPhase.ended when reason == 'helper_missing' => (
      'Update the engine',
      'This engine has no live screen yet. Update it from Setup.',
    ),
    ScreenPhase.ended => ("Can't show the screen", s.lastEnd?.message ?? ''),
    ScreenPhase.reconnecting => switch (reason) {
      'driver_needed' => (
        'This iPhone is not in Smooth mirror',
        'Switch to Smooth mirror to see the screen over USB (Windows asks for permission once).',
      ),
      'not_trusted' => ('Unlock the iPhone and tap "Trust"', ''),
      'locked' => ('Unlock the iPhone', ''),
      'unplugged' || null => (
        'Waiting for the iPhone',
        'Plug it in with a USB cable. The screen comes back by itself.',
      ),
      _ => ("Can't show the screen yet", s.lastEnd?.message ?? ''),
    },
    ScreenPhase.live => ('', ''),
  };
}

/// The helper's hardware-decoding viewer page in WebView2 (Windows).
class _WebScreenView extends StatefulWidget {
  const _WebScreenView({required this.url, this.hevc = false});

  final String url;

  /// The picture is HEVC (iPhones with iOS 27 and later): WebView2 can only
  /// decode it when Windows has the HEVC video extension.
  final bool hevc;

  @override
  State<_WebScreenView> createState() => _WebScreenViewState();
}

/// Microsoft Store page of "HEVC Video Extensions".
const _hevcExtensionUrl = 'ms-windows-store://pdp/?productid=9NMZLZ57R3T7';

class _WebScreenViewState extends State<_WebScreenView> {
  final _controller = WebviewController();
  String? _error;
  bool _ready = false;
  bool _noHevc = false;

  /// Asks the page whether this WebView2 can decode the phone's HEVC video.
  /// Without the decoder the page stays black and says nothing, so Studio says
  /// it instead. Unknown (no answer) leaves the picture alone.
  Future<void> _checkHevc() async {
    try {
      await _controller.executeScript(
        'window.__hevcOk=undefined;'
        'try{VideoDecoder.isConfigSupported({codec:"hev1.1.6.L150.B0",'
        'codedWidth:1290,codedHeight:2796})'
        '.then(r=>{window.__hevcOk=r.supported},()=>{window.__hevcOk=false})}'
        'catch(e){window.__hevcOk=false}',
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      final answer = await _controller.executeScript('String(window.__hevcOk)');
      if (mounted && '$answer'.contains('false')) {
        setState(() => _noHevc = true);
      }
    } on Object {
      // Unknown: keep showing the picture.
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    if (!Platform.isWindows) {
      setState(() => _error = 'The live screen on Linux is coming soon.');
      return;
    }
    try {
      if (await WebviewController.getWebViewVersion() == null) {
        setState(
          () => _error = 'The live screen needs Microsoft Edge WebView2 (built into Windows 11).',
        );
        return;
      }
      await _controller.initialize();
      await _controller.setBackgroundColor(Colors.black);
      await _controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await _controller.loadUrl(widget.url);
      if (mounted) setState(() => _ready = true);
      if (widget.hevc) unawaited(_checkHevc());
    } on Object catch (e) {
      if (mounted) setState(() => _error = "Can't open the picture: $e");
    }
  }

  @override
  void didUpdateWidget(_WebScreenView old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url && _ready) {
      unawaited(_controller.loadUrl(widget.url));
    }
  }

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(XSpace.s4),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: XType.support.copyWith(color: Colors.white70),
          ),
        ),
      );
    }
    if (!_ready) return const SizedBox.shrink();
    if (_noHevc) {
      final launcher = Services.of(context).launcher;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(XSpace.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "Studio can't play this iPhone's video yet",
                textAlign: TextAlign.center,
                style: XType.support.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: XSpace.s2),
              Text(
                'iPhones with iOS 27 send HEVC video, and Windows needs '
                'Microsoft\'s "HEVC Video Extensions" to show it here. Open '
                'the picture in your browser now, or install the extension '
                'and restart Studio.',
                textAlign: TextAlign.center,
                style: XType.support.copyWith(color: Colors.white70),
              ),
              const SizedBox(height: XSpace.s3),
              FilledButton(
                onPressed: () => unawaited(launcher.openUrl(widget.url)),
                child: const Text('Open in browser'),
              ),
              TextButton(
                onPressed: () => unawaited(launcher.openUrl(_hevcExtensionUrl)),
                child: const Text('Get the HEVC extension'),
              ),
            ],
          ),
        ),
      );
    }
    return Webview(_controller, filterQuality: FilterQuality.medium);
  }
}
