import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/product.dart';
import '../../src/setup/setup_controller.dart';
import '../../src/setup/setup_tools.dart';
import '../../src/setup/studio_updater.dart';
import '../common/flutter_sdk_fix.dart';
// Install button downloads and installs the lot, and every row has Update,
// Change and Remove for later.

String _title(SetupToolId id, SetupController setup) => switch (id) {
  SetupToolId.engine => 'XEasy engine (xcross)',
  SetupToolId.hostSet => 'Host tools (Swift, LLVM, Python)',
  _ => setup.pinOf(id)?.name ?? id.name,
};

String _what(SetupToolId id, SetupController setup) => switch (id) {
  SetupToolId.engine =>
    'The free, open-source program that builds your app (GNU AGPL-3.0).',
  SetupToolId.hostSet =>
    'Installed with your system package manager (xcross setup).',
  _ => setup.pinOf(id)?.what ?? '',
};

XStatus _look(ToolStatus s) => switch (s.phase) {
  ToolPhase.installed => XStatus.ready,
  ToolPhase.different => XStatus.warning,
  ToolPhase.missing => XStatus.warning,
  ToolPhase.failed => XStatus.failed,
  ToolPhase.cancelled => XStatus.idle,
  ToolPhase.unknown => XStatus.idle,
  _ => XStatus.running,
};

String _word(ToolStatus s, SetupToolId id) => switch (s.phase) {
  ToolPhase.installed => 'Installed',
  ToolPhase.different =>
    id == SetupToolId.engine ? 'Update ready' : 'Other version',
  ToolPhase.missing => 'Not installed',
  ToolPhase.failed => 'Did not work',
  ToolPhase.cancelled => 'Stopped',
  ToolPhase.unknown => 'Not checked',
  ToolPhase.checking => 'Checkingâ€¦',
  ToolPhase.waiting => 'Waiting',
  ToolPhase.downloading => 'Downloading',
  ToolPhase.verifying => 'Checking file',
  ToolPhase.installing => 'Installing',
};

class ToolsPanel extends StatelessWidget {
  const ToolsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final setup = services.setup;
    final updater = services.studioUpdater;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([setup, services.requirements, updater]),
      builder: (context, _) {
        final adminNames = [
          for (final id in setup.selected)
            if (setup.pinOf(id)?.admin ?? false) _title(id, setup),
        ];
        final free = setup.freeBytes;
        final needed = setup.requiredBytes;
        final lowSpace = free != null && setup.anySelected && free < needed;
        return Column(
          key: const ValueKey('tools-panel'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (updater != null && updater.available != null)
              _StudioUpdateRow(updater: updater),
            for (final id in setup.tools) _ToolRow(id: id),
            const SizedBox(height: XSpace.s3),
            if (setup.running) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      setup.cancelling
                          ? 'Stoppingâ€¦ an installer that already started '
                                'finishes first.'
                          : 'Installing. Keep $productName open until it '
                                'is done; you can use the rest of the app.',
                      style: XType.body.copyWith(color: c.textSecondary),
                    ),
                  ),
                  XButton(
                    key: const ValueKey('tools-cancel'),
                    label: 'Stop',
                    icon: Icons.stop_circle_outlined,
                    variant: XButtonVariant.secondary,
                    onPressed: setup.cancelling ? null : setup.cancel,
                    disabledReason: 'Stoppingâ€¦',
                  ),
                ],
              ),
            ] else ...[
              Wrap(
                spacing: XSpace.s3,
                runSpacing: XSpace.s2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  XButton(
                    key: const ValueKey('tools-install'),
                    label: setup.anySelected
                        ? 'Install (${setup.selected.length})'
                        : 'Install',
                    icon: Icons.download,
                    onPressed: setup.anySelected && !lowSpace
                        ? setup.installSelected
                        : null,
                    disabledReason: !setup.anySelected
                        ? (setup.anyMissing
                              ? 'Tick the tools to install.'
                              : 'Every tool is installed.')
                        : (lowSpace
                              ? 'Free up space on drive C: to install.'
                              : null),
                  ),
                  XButton(
                    label: 'Check again',
                    icon: Icons.refresh,
                    variant: XButtonVariant.secondary,
                    loading: setup.checking || services.readiness.checking,
                    loadingLabel: 'Checkingâ€¦',
                    onPressed: () async {
                      await setup.refresh(clearFailures: true);
                      await services.requirements.recheck();
                    },
                  ),
                  Text(
                    setup.anySelected
                        ? 'Download ${formatBytes(setup.selectedBytes)}'
                              '${free == null ? '' : ' Â· ${formatBytes(free)} free'}'
                        : setup.anyMissing
                        ? 'Nothing ticked.'
                        : 'All tools are installed.',
                    key: const ValueKey('tools-summary'),
                    style: XType.support.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ],
            if (lowSpace) ...[
              const SizedBox(height: XSpace.s2),
              XNote(
                'The drive may not have enough free space: about '
                '${formatBytes(needed)} is needed and ${formatBytes(free)} '
                'is free.',
                icon: Icons.warning_amber_rounded,
              ),
            ],
            if (adminNames.isNotEmpty && !setup.running) ...[
              const SizedBox(height: XSpace.s2),
              XNote(
                'Windows asks for permission once, for '
                '${adminNames.join(' and ')}.',
                icon: Icons.admin_panel_settings_outlined,
              ),
            ],
            if (setup.lastRun case final run? when !setup.running) ...[
              const SizedBox(height: XSpace.s2),
              XNote(_runText(run, setup), key: const ValueKey('tools-result')),
            ],
            const SizedBox(height: XSpace.s2),
            Text(
              'Files come from each maker (Microsoft, swift.org, the LLVM '
              'project on GitHub, python.org, Flutter) and from the engine\'s '
              'public GitHub releases. Each one is checked (its SHA-256 or '
              'its maker\'s signature) before it runs, and a file that does '
              'not pass is deleted.',
              style: XType.support.copyWith(color: c.textMuted),
            ),
          ],
        );
      },
    );
  }

  static String _runText(SetupRunResult run, SetupController setup) {
    String names(List<SetupToolId> ids) =>
        ids.map((id) => _title(id, setup)).join(', ');
    final parts = [
      if (run.installed.isNotEmpty) 'Installed: ${names(run.installed)}.',
      if (run.failed.isNotEmpty)
        'Did not work: ${names(run.failed)}. Open its details, then '
            'click Retry.',
      if (run.cancelled) 'Stopped before the end.',
      if (run.restartNeeded) 'Restart Windows to finish installing.',
    ];
    return parts.isEmpty ? 'Nothing was installed.' : parts.join(' ');
  }
}

class _ToolRow extends StatefulWidget {
  const _ToolRow({required this.id});

  final SetupToolId id;

  @override
  State<_ToolRow> createState() => _ToolRowState();
}

class _ToolRowState extends State<_ToolRow> {
  bool _details = false;
  bool _change = false;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final setup = services.setup;
    final id = widget.id;
    final s = setup.status(id);
    final c = XTheme.of(context).colors;
    final pin = setup.pinOf(id);
    final size = setup.sizeOf(id);
    final selectable = setup.selectable(id);
    final ticked = setup.selected.contains(id);
    final log = setup.logOf(id);
    final version = s.version;
    final facts = [
      if (version != null) 'Installed: $version',
      if (pin?.version != null && pin!.version != version)
        'Tested: ${pin.version}',
      if (size != null && !s.present) 'Download ${formatBytes(size)}',
      if (pin?.installedSize case final disk? when !s.present) 'Disk $disk',
    ];
    final timeLeft = formatTimeLeft(s.received, s.total, s.bytesPerSecond);
    // "Download it myself": for slow or unstable connections, the browser
    // downloads the installer, or the user installs the tool outside Studio.
    final manual = setup.isManual(id);
    final manualOffered =
        setup.canDownloadManually(id) &&
        s.phase != ToolPhase.installed &&
        !s.busy;
    return Container(
      key: ValueKey('tool-${id.name}'),
      margin: const EdgeInsets.only(bottom: XSpace.s2),
      padding: const EdgeInsets.all(XSpace.s3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(XRadius.md),
        border: Border.all(
          color: s.phase == ToolPhase.failed ? c.error : c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 36,
                child: selectable
                    ? Checkbox(
                        key: ValueKey('tool-check-${id.name}'),
                        value: ticked,
                        onChanged: (on) => setup.toggle(id, on ?? false),
                      )
                    : Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Icon(
                          _look(s).icon,
                          size: 18,
                          color: switch (_look(s)) {
                            XStatus.ready => c.success,
                            XStatus.failed => c.error,
                            XStatus.warning => c.warning,
                            _ => c.textMuted,
                          },
                        ),
                      ),
              ),
              const SizedBox(width: XSpace.s2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_title(id, setup), style: XType.section),
                    Text(
                      _what(id, setup),
                      style: XType.support.copyWith(color: c.textSecondary),
                    ),
                    if (facts.isNotEmpty)
                      Text(
                        facts.join(' Â· '),
                        style: XType.support.copyWith(color: c.textMuted),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: XSpace.s2),
              XStatusBadge(status: _look(s), label: _word(s, id)),
            ],
          ),
          if (s.busy) ...[
            const SizedBox(height: XSpace.s2),
            XProgressIndicator(
              label: [
                s.detail ?? _word(s, id),
                if (s.phase == ToolPhase.downloading && s.received != null)
                  '${formatBytes(s.received!)}'
                      '${s.total == null ? '' : ' of ${formatBytes(s.total!)}'}',
                if (s.bytesPerSecond != null &&
                    s.phase == ToolPhase.downloading)
                  '${formatBytes(s.bytesPerSecond!.round())}/s',
                ?timeLeft,
              ].join(' Â· '),
              fraction:
                  s.phase == ToolPhase.downloading ||
                      (s.phase == ToolPhase.installing && s.fraction != null)
                  ? s.fraction
                  : null,
            ),
          ] else if (s.detail != null && s.phase != ToolPhase.installed) ...[
            const SizedBox(height: XSpace.s1),
            Text(
              s.detail!,
              key: ValueKey('tool-detail-${id.name}'),
              style: XType.body.copyWith(
                color: s.phase == ToolPhase.failed ? c.error : c.textSecondary,
              ),
            ),
          ],
          if (!selectable &&
              !s.busy &&
              !ticked &&
              s.phase == ToolPhase.missing &&
              !setup.running &&
              id != SetupToolId.flutter)
            Text(
              '$productName cannot install this here.',
              style: XType.support.copyWith(color: c.textMuted),
            ),
          if (selectable && !ticked && !s.present && !setup.running)
            Text(
              'Not ticked: xcross looks for your own copy. The check after '
              'setup says if it is missing.',
              style: XType.support.copyWith(color: c.textMuted),
            ),
          const SizedBox(height: XSpace.s1),
          Wrap(
            spacing: XSpace.s2,
            runSpacing: XSpace.s1,
            children: [
              if (s.phase == ToolPhase.failed || s.phase == ToolPhase.cancelled)
                XButton(
                  key: ValueKey('tool-retry-${id.name}'),
                  label: 'Retry',
                  icon: Icons.refresh,
                  variant: XButtonVariant.secondary,
                  onPressed: setup.running ? null : () => setup.installOne(id),
                ),
              if (s.phase == ToolPhase.different)
                XButton(
                  key: ValueKey('tool-update-${id.name}'),
                  label: id == SetupToolId.engine
                      ? 'Update'
                      : 'Install ${pin?.version ?? 'the tested version'}',
                  icon: Icons.system_update_alt,
                  variant: XButtonVariant.secondary,
                  onPressed: setup.running || !setup.selectable(id)
                      ? null
                      : () => setup.installOne(id),
                ),
              // The engine and Flutter always offer their choices (your own
              // xcross; another Flutter version), even before they install.
              if (s.present ||
                  s.phase == ToolPhase.failed ||
                  id == SetupToolId.engine ||
                  id == SetupToolId.flutter)
                XButton(
                  key: ValueKey('tool-change-${id.name}'),
                  label: _change ? 'Hide' : 'Changeâ€¦',
                  variant: XButtonVariant.text,
                  onPressed: () => setState(() => _change = !_change),
                ),
              if (manualOffered)
                XButton(
                  key: ValueKey('tool-manual-${id.name}'),
                  label: manual
                      ? 'Let $productName download it'
                      : 'Download it myselfâ€¦',
                  icon: manual ? Icons.download : Icons.open_in_browser,
                  variant: XButtonVariant.text,
                  onPressed: setup.running
                      ? null
                      : () => setup.setManual(id, !manual),
                ),
              if (log.isNotEmpty)
                XButton(
                  key: ValueKey('tool-details-${id.name}'),
                  label: _details ? 'Hide details' : 'Details',
                  variant: XButtonVariant.text,
                  onPressed: () => setState(() => _details = !_details),
                ),
            ],
          ),
          if (setup.canChoosePath(id))
            _ChoosePathArea(
              id: id,
              title: 'Already installed? Show $productName where it is',
            ),
          if (manual && manualOffered) _ManualArea(id: id),
          if (_change) _ChangeArea(id: id),
          if (_details && log.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxHeight: 180),
              margin: const EdgeInsets.only(top: XSpace.s2),
              padding: const EdgeInsets.all(XSpace.s2),
              decoration: BoxDecoration(
                color: c.canvas,
                borderRadius: BorderRadius.circular(XRadius.sm),
              ),
              child: SingleChildScrollView(
                reverse: true,
                child: SelectableText(log.join('\n'), style: XType.mono),
              ),
            ),
        ],
      ),
    );
  }
}

/// How to install [id] outside Studio, and where Studio looks for it.
({String install, String where}) _ownInstallGuide(
  SetupToolId id,
  SetupController setup,
) => switch (id) {
  SetupToolId.vs => (
    install:
        'Run the file. In Visual Studio Installer, tick "Desktop development '
        'with C++" (it has the C++ build tools and the Windows SDK)'
        '${setup.arm64 ? ', and under Individual components tick the C++ ARM64 build tools' : ''}'
        ', then click Install. Windows asks for permission.',
    where:
        "Visual Studio Installer's list. Any Visual Studio 2022 with the C++ "
        '${setup.arm64 ? 'ARM64' : 'x64'} build tools counts.',
  ),
  SetupToolId.llvm => (
    install:
        r'Run the file and keep the folder C:\Program Files\LLVM. Windows asks '
        'for permission.',
    where:
        r'C:\Program Files\LLVM\bin (clang.exe and ld64.lld.exe), or a folder '
        'on PATH.',
  ),
  SetupToolId.swift => (
    install:
        'Run the file and keep the default options. It installs for your '
        'Windows user and adds itself to PATH.',
    where:
        r'swift.exe on PATH, or %LOCALAPPDATA%\Programs\Swift\Toolchains\'
        r'<version>\usr\bin.',
  ),
  SetupToolId.python => (
    install:
        'Run the file, tick "Add python.exe to PATH", then click Install Now.',
    where:
        r'%LOCALAPPDATA%\Programs\Python, python.exe on PATH, or the py '
        'launcher (Python 3.9 or newer).',
  ),
  SetupToolId.git => (
    install:
        'Run the file and keep the default options: they put Git on PATH. '
        'Windows asks for permission.',
    where: r'git.exe on PATH (usually C:\Program Files\Git\cmd).',
  ),
  _ => (install: 'Run the file.', where: 'PATH.'),
};

/// What to select in "Already installed?" for [id]: a general path (the
/// tool can be anywhere, so only the part to select is named), the words
/// under it, and whether it is a file.
({String select, String what, bool file}) _pathHint(
  SetupToolId id,
  SetupController setup,
) {
  final windows = setup.windows;
  final s = windows ? r'\' : '/';
  return switch (id) {
    SetupToolId.engine => (
      select: '<any folder>$s${windows ? 'xcross.exe' : 'xcross'}',
      what:
          'Select the file ${windows ? 'xcross.exe' : 'xcross'} itself, not '
          'the folder it is in.',
      file: true,
    ),
    SetupToolId.flutter => (
      select: '<your Flutter SDK folder>${s}bin',
      what:
          'Select the bin folder inside your Flutter SDK, wherever you put it: '
          'the folder that has ${windows ? 'flutter.bat' : 'flutter'} in it '
          '(the same one you add to PATH).',
      file: false,
    ),
    SetupToolId.swift => (
      select: '<your Swift toolchain folder>${s}usr${s}bin',
      what:
          'Select the usr${s}bin folder inside your Swift toolchain: the '
          'folder that has swift.exe in it.',
      file: false,
    ),
    SetupToolId.llvm => (
      select: '<your LLVM folder>${s}bin',
      what:
          'Select the bin folder inside the folder where LLVM is installed: '
          'the folder that has clang.exe and ld64.lld.exe in it.',
      file: false,
    ),
    SetupToolId.python => (
      select: '<your Python folder>',
      what:
          'Select the folder where Python is installed: the folder that has '
          'python.exe in it (Python 3.9 or newer).',
      file: false,
    ),
    SetupToolId.git => (
      select: '<your Git folder>${s}cmd',
      what:
          'Select the cmd folder inside the folder where Git is installed: '
          'the folder that has git.exe in it.',
      file: false,
    ),
    _ => (select: '', what: '', file: false),
  };
}

/// "Already installed?": the tool is on this PC but was not found. The user
/// shows Studio where it is (Browseâ€¦), and the hint under the field says
/// exactly what to choose.
class _ChoosePathArea extends StatefulWidget {
  const _ChoosePathArea({required this.id, required this.title});

  final SetupToolId id;

  /// "Already installed? â€¦" on a missing row; "Use a copy in another
  /// folder? â€¦" under Changeâ€¦.
  final String title;

  @override
  State<_ChoosePathArea> createState() => _ChoosePathAreaState();
}

class _ChoosePathAreaState extends State<_ChoosePathArea> {
  String? _path;
  String? _error;
  bool _checking = false;

  Future<void> _use(String? chosen) async {
    if (chosen == null || chosen.trim().isEmpty || _checking) return;
    final setup = Services.of(context).setup;
    setState(() {
      _path = chosen;
      _error = null;
      _checking = true;
    });
    final error = await setup.useChosenPath(widget.id, chosen);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final setup = Services.of(context).setup;
    final id = widget.id;
    final c = XTheme.of(context).colors;
    final hint = _pathHint(id, setup);
    final name = _title(id, setup);
    return Container(
      key: ValueKey('tool-path-area-${id.name}'),
      margin: const EdgeInsets.only(top: XSpace.s2),
      padding: const EdgeInsets.all(XSpace.s2),
      decoration: BoxDecoration(
        color: c.canvas,
        borderRadius: BorderRadius.circular(XRadius.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: XType.section),
          const SizedBox(height: XSpace.s2),
          XFilePickerField(
            key: ValueKey('tool-path-${id.name}'),
            label: hint.file ? '$name file' : '$name folder',
            directory: !hint.file,
            extensions: hint.file && setup.windows ? const ['exe'] : const [],
            value: _path,
            error: _error,
            onChanged: _use,
          ),
          const SizedBox(height: XSpace.s2),
          Row(
            key: ValueKey('tool-path-hint-${id.name}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lightbulb_outline, size: 16, color: c.textMuted),
              const SizedBox(width: XSpace.s1),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Select: ${hint.select}',
                      style: XType.mono.copyWith(color: c.textPrimary),
                    ),
                    Text(
                      hint.what,
                      style: XType.body.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_checking) ...[
            const SizedBox(height: XSpace.s2),
            const XProgressIndicator(label: 'Checking the folderâ€¦'),
          ],
        ],
      ),
    );
  }
}

/// "Download it myselfâ€¦": the browser downloads the installer and Studio
/// installs that file, or the user installs the tool outside Studio.
class _ManualArea extends StatefulWidget {
  const _ManualArea({required this.id});

  final SetupToolId id;

  @override
  State<_ManualArea> createState() => _ManualAreaState();
}

class _ManualAreaState extends State<_ManualArea> {
  String? _folder;
  String? _folderError;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final setup = services.setup;
    final id = widget.id;
    final c = XTheme.of(context).colors;
    final url = setup.downloadUrl(id)!;
    final name = setup.downloadFileName(id)!;
    final size = setup.sizeOf(id);
    final folder = setup.downloadFolder(id);
    final browser = setup.browserFolder;
    final found = setup.localInstaller(id);
    final source = setup.pinOf(id)?.download(arm64: setup.arm64);
    final check = source?.sha256 != null
        ? 'its SHA-256'
        : source?.signer != null
        ? "${source!.signer!.replaceFirst(RegExp('^O='), '')}'s signature"
        : 'it';
    final guide = _ownInstallGuide(id, setup);
    final programs = SetupController.programsOf(id);
    final pipVersion = setup.pinOf(SetupToolId.pymobiledevice3)?.version;
    final pipCommand =
        'py -m pip install --user pymobiledevice3'
        '${pipVersion == null ? '' : '==$pipVersion'}';

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(bottom: XSpace.s1),
      child: Text(text, style: XType.section),
    );
    Widget line(String text, {Color? color}) =>
        Text(text, style: XType.body.copyWith(color: color ?? c.textSecondary));
    Widget path(String text, {required String copyTooltip}) => Row(
      children: [
        Expanded(
          child: SelectableText(
            text,
            style: XType.mono.copyWith(color: c.textPrimary),
          ),
        ),
        XCopyButton(text: text, tooltip: copyTooltip),
      ],
    );
    Widget step(int number, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: XSpace.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Text(
              '$number.',
              style: XType.body.copyWith(color: c.textMuted),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
        ],
      ),
    );

    return Container(
      key: ValueKey('tool-manual-area-${id.name}'),
      margin: const EdgeInsets.only(top: XSpace.s2),
      padding: const EdgeInsets.all(XSpace.s3),
      decoration: BoxDecoration(
        color: c.canvas,
        borderRadius: BorderRadius.circular(XRadius.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading('Download it yourself'),
          step(1, [
            line(
              'Download the file in your browser'
              '${size == null ? '' : ' (${formatBytes(size)})'}. A browser '
              'can continue a download that stops.',
            ),
            const SizedBox(height: XSpace.s1),
            Wrap(
              spacing: XSpace.s2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                XButton(
                  key: ValueKey('tool-manual-open-${id.name}'),
                  label: 'Open download link',
                  icon: Icons.open_in_new,
                  variant: XButtonVariant.secondary,
                  onPressed: () => services.launcher.openUrl(url),
                ),
                XCopyButton(text: url, tooltip: 'Copy link'),
              ],
            ),
            Text(name, style: XType.mono.copyWith(color: c.textMuted)),
          ]),
          step(2, [
            line(
              'Leave it in your Downloads folder'
              '${browser == null ? '' : ' ($browser)'}, or put it in this '
              'folder. Keep the file name.',
            ),
            path(folder, copyTooltip: 'Copy folder'),
            Wrap(
              spacing: XSpace.s2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                XButton(
                  label: 'Open folder',
                  icon: Icons.folder_open,
                  variant: XButtonVariant.text,
                  onPressed: () => services.launcher.openFolder(
                    setup.prepareDownloadFolder(id),
                  ),
                ),
                XButton(
                  key: ValueKey('tool-manual-look-${id.name}'),
                  label: 'Look again',
                  icon: Icons.refresh,
                  variant: XButtonVariant.text,
                  onPressed: setup.lookForFiles,
                ),
              ],
            ),
            if (found != null)
              Row(
                key: ValueKey('tool-manual-found-${id.name}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.check_circle, size: 16, color: c.success),
                  const SizedBox(width: XSpace.s1),
                  Expanded(
                    child: line('Found: ${found.path}', color: c.success),
                  ),
                ],
              )
            else
              line('Not found yet.', color: c.textMuted),
          ]),
          step(3, [
            line(
              'Click Install (or Retry). $productName checks the file '
              '($check) and installs it. Nothing is downloaded.',
            ),
          ]),
          const SizedBox(height: XSpace.s2),
          heading('Or install it yourself'),
          step(1, [line(guide.install)]),
          step(2, [line('$productName looks in: ${guide.where}')]),
          // The row's "Already installed?" field does this when it shows.
          if (programs.isNotEmpty && setup.canChoosePath(id))
            step(3, [
              line(
                'Installed it in another folder? Choose that folder under '
                '"Already installed?" above.',
              ),
            ])
          else if (programs.isNotEmpty)
            step(3, [
              XFilePickerField(
                key: ValueKey('tool-manual-folder-${id.name}'),
                label: 'Installed it in another folder?',
                hint:
                    'Choose the folder that has ${programs.first} in it. '
                    '$productName adds it to your PATH.',
                value: _folder,
                error: _folderError,
                onChanged: (chosen) async {
                  if (chosen == null || chosen.isEmpty || setup.running) return;
                  final error = await setup.useFolder(id, chosen);
                  if (!mounted) return;
                  setState(() {
                    _folder = error == null ? chosen : null;
                    _folderError = error;
                  });
                },
              ),
            ]),
          step(programs.isNotEmpty ? 4 : 3, [
            line(
              'Click Check again under the list. The row turns green when '
              '$productName finds the tool.',
            ),
          ]),
          if (id == SetupToolId.python) ...[
            line(
              'pymobiledevice3 installs with pip after Python. To do it '
              'yourself, run this in a terminal:',
            ),
            path(pipCommand, copyTooltip: 'Copy command'),
          ],
        ],
      ),
    );
  }
}

/// "Changeâ€¦": the row's other choices.
class _ChangeArea extends StatelessWidget {
  const _ChangeArea({required this.id});

  final SetupToolId id;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final setup = services.setup;
    final requirements = services.requirements;
    final c = XTheme.of(context).colors;
    final busy = setup.running;
    Widget reinstall() => XButton(
      key: ValueKey('tool-reinstall-${id.name}'),
      label: 'Reinstall',
      icon: Icons.restart_alt,
      variant: XButtonVariant.secondary,
      onPressed: busy || !setup.canInstall(id)
          ? null
          : () => setup.installOne(id),
      disabledReason: '$productName cannot install this here.',
    );
    final windows = requirements.windows;
    return Padding(
      padding: const EdgeInsets.only(top: XSpace.s2),
      child: switch (id) {
        SetupToolId.engine => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            XFilePickerField(
              key: const ValueKey('engine-path'),
              label: 'Use my own xcross',
              hint:
                  'Leave empty to use the engine $productName installs. Or '
                  'choose ${windows ? 'xcross.exe' : 'xcross'} from another '
                  'folder.',
              directory: false,
              extensions: windows ? const ['exe'] : const [],
              value: requirements.chosenEngine,
              onChanged: busy ? (_) {} : setup.useEngineAt,
            ),
            const SizedBox(height: XSpace.s1),
            Text(
              'Using: ${services.settings.effectiveInvocation}',
              key: const ValueKey('engine-in-use'),
              style: XType.mono.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: XSpace.s2),
            Wrap(
              spacing: XSpace.s2,
              children: [
                reinstall(),
                if (services.engineInstaller?.executable != null)
                  XButton(
                    label: 'Remove',
                    variant: XButtonVariant.text,
                    onPressed: busy
                        ? null
                        : () async {
                            final ok = await showXConfirmDialog(
                              context,
                              title: 'Remove the engine?',
                              message:
                                  '$productName deletes the engine folder it '
                                  'installed: '
                                  '${services.engineInstaller!.managedDirectory}. '
                                  'Nothing else is deleted. Builds need it '
                                  'again before they can run.',
                              confirmLabel: 'Remove',
                              destructive: true,
                            );
                            if (ok) {
                              await setup.removeEngine();
                            }
                          },
                  ),
              ],
            ),
          ],
        ),
        SetupToolId.flutter => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: reinstall(),
            ),
            // The row shows it above when Flutter is missing.
            if (setup.pathSupported(id) && !setup.canChoosePath(id)) ...[
              _ChoosePathArea(
                id: id,
                title:
                    'Use your own Flutter SDK? Show $productName where it is',
              ),
            ],
            const SizedBox(height: XSpace.s2),
            const FlutterSdkSettingsCard(),
          ],
        ),
        _ => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'xcross uses the copy it finds on PATH (and LLVM in Program '
              'Files).',
              style: XType.support.copyWith(color: c.textSecondary),
            ),
            // The row shows it above when the tool is missing.
            if (setup.pathSupported(id) && !setup.canChoosePath(id))
              _ChoosePathArea(
                id: id,
                title:
                    'Use a copy in another folder? Show $productName where '
                    'it is',
              ),
            const SizedBox(height: XSpace.s2),
            Wrap(
              spacing: XSpace.s2,
              children: [
                reinstall(),
                if (windows && id != SetupToolId.pymobiledevice3)
                  XButton(
                    label: 'Uninstall in Windows settings',
                    icon: Icons.open_in_new,
                    variant: XButtonVariant.text,
                    onPressed: () =>
                        services.launcher.openUrl('ms-settings:appsfeatures'),
                  ),
              ],
            ),
          ],
        ),
      },
    );
  }
}

/// "Update XEasy Studio" (D4): a newer release than this build.
class _StudioUpdateRow extends StatelessWidget {
  const _StudioUpdateRow({required this.updater});

  final StudioUpdater updater;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final release = updater.available!;
    final progress = updater.progress;
    return Container(
      key: const ValueKey('studio-update'),
      margin: const EdgeInsets.only(bottom: XSpace.s3),
      padding: const EdgeInsets.all(XSpace.s3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(XRadius.md),
        border: Border.all(color: c.primary),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$productName ${release.version} is ready '
                  '(you have ${updater.currentVersion}).',
                  style: XType.section,
                ),
              ),
              XButton(
                key: const ValueKey('studio-update-install'),
                label: updater.installsItself
                    ? 'Update $productName'
                    : 'Download $productName',
                icon: Icons.system_update_alt,
                loading: updater.busy,
                loadingLabel: 'Updatingâ€¦',
                onPressed: updater.install,
              ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: XSpace.s2),
            XProgressIndicator(
              label: progress.detail ?? 'Updatingâ€¦',
              fraction: progress.fraction,
            ),
          ],
          if (updater.error case final error?) ...[
            const SizedBox(height: XSpace.s1),
            Text(error, style: XType.body.copyWith(color: c.error)),
          ],
          const SizedBox(height: XSpace.s1),
          Text(
            updater.installsItself
                ? '$productName closes, the installer updates it (no '
                      'administrator permission needed), and it opens again.'
                : 'The download page opens in your browser. Unpack the new '
                      'archive and use it in place of this folder.',
            style: XType.support.copyWith(color: c.textMuted),
          ),
        ],
      ),
    );
  }
}
