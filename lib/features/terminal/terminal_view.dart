import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:xterm/xterm.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/terminal/terminal_links.dart';
import '../../src/terminal/terminal_session.dart';
import '../../src/workbench/ide_settings.dart';
import '../run/run_view.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';
import 'quick_commands.dart';
import 'terminal_crt.dart';

/// The Terminal tool window (spec 044 §3.4): tabs of shells that start in
/// the project folder with the project's Flutter, Dart and xcross on PATH.
/// Optional Retro CRT look, quick-command chips and Ctrl+click links.
class TerminalPanel extends StatefulWidget {
  const TerminalPanel({super.key, required this.session});

  final ProjectSession session;

  @override
  State<TerminalPanel> createState() => _TerminalPanelState();
}

class _TerminalPanelState extends State<TerminalPanel> {
  TerminalManager get terminals => widget.session.terminals;
  IdeSettings get settings => widget.session.ide.settings;

  /// Sessions that already showed the CRT boot screen.
  final _booted = Expando<bool>();
  TerminalSession? _booting;

  /// Link highlights per session, replaced on every scan.
  final _linkMarks = Expando<List<TerminalHighlight>>();
  TerminalSession? _watched;
  Timer? _scan;

  @override
  void initState() {
    super.initState();
    if (widget.session.trusted && terminals.sessions.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && terminals.sessions.isEmpty) terminals.open();
      });
    }
  }

  @override
  void dispose() {
    _scan?.cancel();
    _watched?.outputTick.removeListener(_scheduleScan);
    super.dispose();
  }

  TerminalTheme _theme(XColors c, bool dark) => TerminalTheme(
    cursor: c.primary,
    selection: c.selection.withValues(alpha: 0.6),
    foreground: c.textPrimary,
    background: c.console,
    black: dark ? const Color(0xFF1B1D23) : const Color(0xFF000000),
    red: c.error,
    green: c.success,
    yellow: c.warning,
    blue: c.primary,
    magenta: const Color(0xFFC678DD),
    cyan: c.info,
    white: dark ? const Color(0xFFD0D3DA) : const Color(0xFF6B7280),
    brightBlack: c.textMuted,
    brightRed: c.error,
    brightGreen: c.success,
    brightYellow: c.warning,
    brightBlue: c.primaryHover,
    brightMagenta: const Color(0xFFD7A1F9),
    brightCyan: c.info,
    brightWhite: dark ? const Color(0xFFFFFFFF) : const Color(0xFF111318),
    searchHitBackground: c.warning.withValues(alpha: 0.4),
    searchHitBackgroundCurrent: c.warning,
    searchHitForeground: c.textPrimary,
  );

  // --------------------------------------------------------------- links

  void _watch(TerminalSession? session) {
    if (_watched == session) return;
    _watched?.outputTick.removeListener(_scheduleScan);
    _watched = session;
    session?.outputTick.addListener(_scheduleScan);
    _scheduleScan();
  }

  void _scheduleScan() {
    _scan?.cancel();
    _scan = Timer(const Duration(milliseconds: 150), _markLinks);
  }

  /// Tints the links in the last few screens of output.
  void _markLinks() {
    final session = _watched;
    if (!mounted || session == null || terminals.active != session) return;
    final terminal = session.terminal;
    for (final h in _linkMarks[session] ?? const <TerminalHighlight>[]) {
      h.dispose();
    }
    final lines = terminal.buffer.lines.length;
    final color = _chrome(XTheme.of(context).colors).link;
    final marks = <TerminalHighlight>[];
    for (final link in linksInRows(
      terminal,
      lines - terminal.viewHeight * 3,
      lines - 1,
    )) {
      for (final c in link.cells) {
        marks.add(
          session.controller.highlight(
            p1: terminal.buffer.createAnchor(c.start, c.row),
            p2: terminal.buffer.createAnchor(c.end, c.row),
            color: color.withValues(alpha: 0.16),
          ),
        );
      }
    }
    _linkMarks[session] = marks;
  }

  void _onTapUp(TerminalSession session, CellOffset offset) {
    if (!HardwareKeyboard.instance.isControlPressed) return;
    final hit = linkAt(session.terminal, offset);
    if (hit == null) return;
    if (hit.web) {
      unawaited(Services.of(context).launcher.openUrl(hit.link.target));
    } else {
      unawaited(openOutputLink(context, widget.session, hit.link));
    }
  }

  // ------------------------------------------------------------- helpers

  TerminalChrome _chrome(XColors c) => settings.terminalCrt
      ? TerminalChrome.crt(settings.terminalPhosphor)
      : TerminalChrome.ide(c);

  void _runCommand(String command, {required bool run}) {
    final session = terminals.active ?? terminals.open();
    session.send(run ? '$command\r' : command);
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (!widget.session.trusted) {
      return PanelHint(
        ProjectSession.safeModeReason,
        icon: Icons.shield_outlined,
        action: FilledButton(
          onPressed: widget.session.trust,
          child: const Text('Trust project'),
        ),
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([terminals, settings]),
      builder: (context, _) {
        final active = terminals.active;
        _watch(active);
        final chrome = _chrome(c);
        final crt = settings.terminalCrt;
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        if (active != null && _booted[active] == null) {
          _booted[active] = true;
          _booting = crt && !reduceMotion ? active : null;
        }
        return ColoredBox(
          color: chrome.background,
          child: Column(
            children: [
              _TabStrip(terminals: terminals, chrome: chrome),
              QuickCommandsBar(
                settings: settings,
                chrome: chrome,
                onCommand: _runCommand,
              ),
              Container(height: 1, color: chrome.border),
              Expanded(
                child: active == null
                    ? PanelHint(
                        'No terminal open.',
                        action: FilledButton(
                          onPressed: () => terminals.open(),
                          child: const Text('Open a terminal'),
                        ),
                      )
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(
                            color: chrome.background,
                            padding: const EdgeInsets.only(left: 8, top: 6),
                            child: TerminalView(
                              active.terminal,
                              key: ObjectKey(active),
                              controller: active.controller,
                              autofocus: true,
                              // xterm 4.0.0 attaches to the text input
                              // without a view id, which Flutter on Windows
                              // refuses ("view ID is null"), so typed letters
                              // were lost. Key events carry the characters.
                              hardwareKeyboardOnly: true,
                              theme: crt
                                  ? crtTheme(settings.terminalPhosphor)
                                  : _theme(c, dark),
                              onTapUp: (_, offset) => _onTapUp(active, offset),
                              textStyle: const TerminalStyle(
                                fontFamily: XType.code,
                                fontFamilyFallback: [
                                  'Cascadia Mono',
                                  'Consolas',
                                  'Segoe UI',
                                  'Arial',
                                ],
                                fontSize: 13,
                              ),
                            ),
                          ),
                          if (crt)
                            CrtOverlay(
                              chrome: chrome,
                              scanlines: settings.terminalScanlines,
                              flickerKey: active,
                            ),
                          if (crt && _booting == active)
                            CrtBootSplash(
                              key: ObjectKey(active),
                              chrome: chrome,
                              lines: crtBootLines(
                                shell: active.profile.name,
                                folder: p.basename(active.workingDirectory),
                              ),
                              onDone: () {
                                if (mounted) setState(() => _booting = null);
                              },
                            ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({required this.terminals, required this.chrome});

  final TerminalManager terminals;
  final TerminalChrome chrome;

  @override
  Widget build(BuildContext context) {
    final sessions = terminals.sessions;
    return Container(
      height: 32,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              chrome.foreground.withValues(alpha: chrome.crt ? 0.06 : 0.02),
              chrome.panel,
            ),
            chrome.panel,
          ],
        ),
        border: Border(bottom: BorderSide(color: chrome.border)),
      ),
      child: Row(
        children: [
          if (chrome.crt)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
              child: Text(
                '▓ TERM',
                style: XType.mono.copyWith(
                  fontSize: 11,
                  color: chrome.dim,
                  letterSpacing: 1.5,
                  shadows: chrome.textGlow(chrome.dim),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < sessions.length; i++)
                  _TerminalTab(
                    key: ObjectKey(sessions[i]),
                    index: i + 1,
                    session: sessions[i],
                    active: sessions[i] == terminals.active,
                    chrome: chrome,
                    onSelect: () => terminals.select(sessions[i]),
                    onClose: () => terminals.close(sessions[i]),
                  ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'New terminal',
            icon: Icon(Icons.add, size: 18, color: chrome.foreground),
            onSelected: (id) => terminals.open(profileId: id),
            itemBuilder: (context) => [
              for (final profile in terminals.profiles())
                PopupMenuItem(value: profile.id, child: Text(profile.name)),
            ],
          ),
        ],
      ),
    );
  }
}

/// A tab pill: slides and fades in when opened, glows when active or hovered,
/// with a dot that pulses while output is arriving.
class _TerminalTab extends StatefulWidget {
  const _TerminalTab({
    super.key,
    required this.index,
    required this.session,
    required this.active,
    required this.chrome,
    required this.onSelect,
    required this.onClose,
  });

  final int index;
  final TerminalSession session;
  final bool active;
  final TerminalChrome chrome;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  State<_TerminalTab> createState() => _TerminalTabState();
}

class _TerminalTabState extends State<_TerminalTab>
    with SingleTickerProviderStateMixin {
  late final _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  bool _hover = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_enter.isDismissed) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _enter.value = 1;
      } else {
        unawaited(_enter.forward());
      }
    }
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = widget.chrome;
    final s = widget.session;
    final motion = XMotion.of(
      XMotion.hover,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
    final lit = widget.active || _hover;
    final name = s.title.isEmpty ? s.profile.name : s.title;
    final curve = CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic);
    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, -0.4),
          end: Offset.zero,
        ).animate(curve),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTap: widget.onSelect,
            onTertiaryTapUp: (_) => widget.onClose(),
            child: AnimatedContainer(
              duration: motion,
              margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
              padding: const EdgeInsets.only(left: 8, right: 4),
              decoration: BoxDecoration(
                color: widget.active
                    ? chrome.foreground.withValues(alpha: 0.12)
                    : (_hover
                          ? chrome.foreground.withValues(alpha: 0.06)
                          : Colors.transparent),
                borderRadius: BorderRadius.circular(chrome.crt ? 2 : 6),
                border: Border.all(
                  color: widget.active
                      ? chrome.accent.withValues(alpha: 0.7)
                      : Colors.transparent,
                ),
                boxShadow: widget.active
                    ? chrome.glow(chrome.accent, strength: 0.6)
                    : null,
              ),
              child: Row(
                children: [
                  _ActivityDot(session: s, chrome: chrome),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(
                      chrome.crt ? '[${widget.index}] $name' : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: (chrome.crt ? XType.mono : XType.statusMeta)
                          .copyWith(
                            fontSize: chrome.crt ? 11.5 : null,
                            color: lit ? chrome.foreground : chrome.dim,
                            shadows: widget.active
                                ? chrome.textGlow(chrome.foreground)
                                : null,
                          ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  CommandBadge(session: s, chrome: chrome),
                  const SizedBox(width: 2),
                  AnimatedOpacity(
                    duration: motion,
                    opacity: lit ? 1 : 0.35,
                    child: InkWell(
                      onTap: widget.onClose,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(Icons.close, size: 13, color: chrome.dim),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The tab's dot: pulses while output arrives or a command runs, red when
/// the shell itself ended with an error.
class _ActivityDot extends StatefulWidget {
  const _ActivityDot({required this.session, required this.chrome});

  final TerminalSession session;
  final TerminalChrome chrome;

  @override
  State<_ActivityDot> createState() => _ActivityDotState();
}

class _ActivityDotState extends State<_ActivityDot>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );

  Listenable _sources(TerminalSession s) =>
      Listenable.merge([s.busy, s.command]);
  late Listenable _listening = _sources(widget.session);

  @override
  void initState() {
    super.initState();
    _listening.addListener(_update);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(_ActivityDot old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _listening.removeListener(_update);
      _listening = _sources(widget.session)..addListener(_update);
      _update();
    }
  }

  bool get _active =>
      widget.session.busy.value ||
      widget.session.command.value.phase == CommandPhase.running;

  void _update() {
    if (!mounted) return;
    final animate = _active && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_pulse.isAnimating) {
      unawaited(_pulse.repeat(reverse: true));
    } else if (!animate && _pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _listening.removeListener(_update);
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final chrome = widget.chrome;
    final ended = !s.running;
    final colour = ended
        ? (s.exitCode == 0 || s.exitCode == null ? chrome.dim : chrome.bad)
        : (_active ? chrome.accent : chrome.foreground);
    return Tooltip(
      message: ended
          ? (s.problem ?? 'Shell ended (exit code ${s.exitCode})')
          : (_active ? 'Working' : 'Ready'),
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, _) {
          final t = _pulse.value;
          return Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colour.withValues(alpha: ended ? 0.6 : 1 - t * 0.5),
              boxShadow: ended
                  ? null
                  : [
                      BoxShadow(
                        color: colour.withValues(alpha: 0.5 * (0.4 + t)),
                        blurRadius: 4 + 6 * t,
                        spreadRadius: t,
                      ),
                    ],
            ),
          );
        },
      ),
    );
  }
}

/// `1.2s`, `850ms`, `2m 05s`.
String formatCommandTime(Duration d) {
  final ms = d.inMilliseconds;
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final s = d.inSeconds;
  return '${s ~/ 60}m ${(s % 60).toString().padLeft(2, '0')}s';
}

/// The last command's state next to the tab name: a spinner and a live
/// timer while it runs, then ✓ with the time or ✗ with the exit code.
/// Nothing for shells without Studio's setup.
class CommandBadge extends StatefulWidget {
  const CommandBadge({super.key, required this.session, required this.chrome});

  final TerminalSession session;
  final TerminalChrome chrome;

  @override
  State<CommandBadge> createState() => _CommandBadgeState();
}

class _CommandBadgeState extends State<CommandBadge> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.session.command.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(CommandBadge old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      old.session.command.removeListener(_changed);
      widget.session.command.addListener(_changed);
      _changed();
    }
  }

  void _changed() {
    final running = widget.session.command.value.phase == CommandPhase.running;
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running) {
      _tick?.cancel();
      _tick = null;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.session.command.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = widget.chrome;
    final status = widget.session.command.value;
    final style = XType.mono.copyWith(fontSize: 10.5);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final Widget child = switch (status.phase) {
      CommandPhase.none => const SizedBox.shrink(key: ValueKey('none')),
      CommandPhase.running => Row(
        key: const ValueKey('running'),
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 10,
            height: 10,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              color: chrome.accent,
              value: reduce ? 0.7 : null,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            _clock(DateTime.now().difference(status.startedAt!)),
            style: style.copyWith(color: chrome.accent),
          ),
        ],
      ),
      CommandPhase.succeeded => Row(
        key: const ValueKey('ok'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check, size: 12, color: chrome.ok),
          const SizedBox(width: 2),
          Text(
            formatCommandTime(status.duration!),
            style: style.copyWith(
              color: chrome.ok,
              shadows: chrome.textGlow(chrome.ok),
            ),
          ),
        ],
      ),
      CommandPhase.failed => Row(
        key: const ValueKey('failed'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.close, size: 12, color: chrome.bad),
          const SizedBox(width: 2),
          Text(
            'exit ${status.exitCode}',
            style: style.copyWith(
              color: chrome.bad,
              shadows: chrome.textGlow(chrome.bad),
            ),
          ),
        ],
      ),
    };
    return Tooltip(
      message: switch (status.phase) {
        CommandPhase.none => '',
        CommandPhase.running => 'Command running',
        CommandPhase.succeeded =>
          'Last command succeeded in ${formatCommandTime(status.duration!)}',
        CommandPhase.failed =>
          'Last command failed with exit code ${status.exitCode} after '
              '${formatCommandTime(status.duration!)}',
      },
      child: AnimatedSwitcher(
        duration: XMotion.of(
          const Duration(milliseconds: 220),
          reduceMotion: reduce,
        ),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween(begin: 0.6, end: 1.0).animate(
              CurvedAnimation(parent: animation, curve: Curves.easeOutBack),
            ),
            child: child,
          ),
        ),
        child: child,
      ),
    );
  }

  static String _clock(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}
