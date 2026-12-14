import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/cli/xcross_events.dart';
import '../../src/product.dart';
import '../../src/release/ipa_icon_check.dart';
import '../../src/state/job.dart';
import '../../src/state/settings.dart';
import '../common/app_info_view.dart';
import '../common/job_views.dart';
import '../signing/team_key.dart';
import 'developer_mode_hint.dart';
import 'device_screen_panel.dart';

// The iPhone parts of Build & Run (they were the Devices page): the connected
// iPhones, installing an .ipa, and the apps on the iPhone.

/// The iPhones connected to this computer, each requirement shown, with the
/// USB tunnel.
class IPhoneSection extends StatefulWidget {
  const IPhoneSection({super.key});

  @override
  State<IPhoneSection> createState() => _IPhoneSectionState();
}

class _IPhoneSectionState extends State<IPhoneSection> {
  Job? _tunnel;

  List<XRequirement> _requirements(ConnectedDevice device) {
    final major = int.tryParse((device.osVersion ?? '').split('.').first);
    return [
      XRequirement(
        XStatus.ready,
        'Connected over ${device.connection.toUpperCase()}',
        detail:
            'listed by usbmux; unlock the phone and tap Trust if a '
            'command reports it is not trusted',
      ),
      if (major == null)
        const XRequirement(XStatus.idle, 'iOS version unknown')
      else if (major < 15)
        XRequirement(
          XStatus.failed,
          'iOS ${device.osVersion} is not supported',
          detail: '$productName needs iOS 15 or newer',
        )
      else if (device.legacy)
        XRequirement(
          XStatus.warning,
          'iOS ${device.osVersion}: release and profile only',
          detail:
              'debug needs a debugger; apps open through your developer '
              'disk image (below) or from their icon',
        )
      else
        XRequirement(
          XStatus.ready,
          'iOS ${device.osVersion}',
          detail: 'debug runs need the developer tunnel (Prepare USB tunnel)',
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    final controller = services.devices;
    return ListenableBuilder(
      // The tunnel job too: its button shows "running" until the job ends.
      listenable: Listenable.merge([settings, controller, ?_tunnel]),
      builder: (context, _) {
        final devices = controller.devices;
        final selected = controller.selected;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // it is on.
            DeveloperModeHint(devices: devices),
            // Feature 048: the live iPhone screen (also for an iPhone in
            // Smooth mode, which this list does not show).
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.only(bottom: XSpace.s3),
                child: XButton(
                  label: 'Show iPhone screen',
                  icon: Icons.smartphone,
                  variant: XButtonVariant.secondary,
                  onPressed: () => showDeviceScreen(context),
                ),
              ),
            ),
            if (devices == null)
              const XCard(child: XNote('Looking for iPhonesâ€¦'))
            else if (devices.isEmpty)
              XCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const XEmptyState(
                      icon: Icons.phone_iphone,
                      title: 'No iPhone connected',
                      message:
                          'Connect the iPhone by USB, unlock it and tap '
                          '"Trust" on the phone, then refresh.',
                    ),
                    if (controller.listing != null)
                      JobDiagnostics(job: controller.listing!),
                  ],
                ),
              )
            else
              for (final (i, device) in devices.indexed) ...[
                if (i > 0) const SizedBox(height: XSpace.s3),
                XDeviceCard(
                  name: device.name,
                  osVersion: device.osVersion,
                  transport: device.connection.toUpperCase(),
                  udid: device.udid,
                  state: XDeviceState.connected,
                  selected: device.udid == settings.udid,
                  onTap: () => controller.select(device.udid),
                  requirements: _requirements(device),
                  actions: [
                    if (device.udid != settings.udid)
                      XButton(
                        label: 'Use this iPhone',
                        variant: XButtonVariant.secondary,
                        onPressed: () => controller.select(device.udid),
                      ),
                    if (!device.legacy)
                      XButton(
                        label: 'Prepare USB tunnel',
                        icon: Icons.cable,
                        variant: XButtonVariant.secondary,
                        loading: _tunnel?.isRunning ?? false,
                        loadingLabel: 'Tunnel runningâ€¦',
                        onPressed: () => setState(
                          () => _tunnel = services.jobs.run(
                            'Tunnel',
                            XcrossCommands.tunnel(),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            if (selected != null && !selected.legacy) ...[
              const SizedBox(height: XSpace.s3),
              const XNote(
                'Prepare USB tunnel runs "xcross tunnel" (mount the developer '
                'disk image, start the iOS 17+ tunnel). It needs an '
                'Administrator terminal on Windows or sudo on Linux; started '
                'from here without those rights it stops with an explanation.',
                icon: Icons.info_outline,
              ),
            ],
            if (_tunnel != null) ...[
              const SizedBox(height: XSpace.s3),
              JobConsole(job: _tunnel!, height: 160),
            ],
          ],
        );
      },
    );
  }
}

/// Signs an .ipa with the team key and installs it on the iPhone, or only
/// signs it.
class InstallIpaCard extends StatefulWidget {
  const InstallIpaCard({super.key});

  @override
  State<InstallIpaCard> createState() => _InstallIpaCardState();
}

class _InstallIpaCardState extends State<InstallIpaCard> {
  Job? _install;
  bool _launch = true;

  /// The project [Settings.lastIpa] was last matched to.
  String? _matchedProject;
  bool _matched = false;

  /// Points the .ipa at the open project's newest build when the project
  /// changes: an .ipa from another project, or none, is replaced by it; one
  /// from the project before, with no build in this one, is cleared.
  void _followProject(Settings settings) {
    final project = settings.projectPath;
    if (_matched && project == _matchedProject) return;
    final previous = _matched ? _matchedProject : null;
    _matched = true;
    _matchedProject = project;
    final current = settings.lastIpa;
    final latest = project == null ? null : IpaIconCheck.latestIpa(project);
    final inProject =
        current != null &&
        project != null &&
        p.isWithin(project, current) &&
        File(current).existsSync();
    String? next = current;
    if (latest != null && !inProject) {
      next = latest.path;
    } else if (latest == null &&
        current != null &&
        previous != null &&
        p.isWithin(previous, current)) {
      next = null;
    }
    if (next != current) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) settings.update((s) => s.lastIpa = next);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    return ListenableBuilder(
      // The install job too: the buttons show "Installingâ€¦" until it ends.
      listenable: Listenable.merge([settings, services.readiness, ?_install]),
      builder: (context, _) {
        _followProject(settings);
        final project = settings.projectPath;
        final latest = project == null
            ? null
            : IpaIconCheck.latestIpa(project)?.path;
        final running = _install?.isRunning ?? false;
        final teamKey = teamKeyMissingReason(services.readiness.savedSignIn);
        return XCard(
          title: 'Install an app (.ipa)',
          subtitle:
              'Signs with your App Store Connect team key and installs over '
              'USB (iOS 15+). Your file is never modified.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              XFilePickerField(
                key: const ValueKey('install-ipa'),
                label: '.ipa file',
                directory: false,
                extensions: const ['ipa'],
                value: settings.lastIpa,
                hint: latest != null && settings.lastIpa == latest
                    ? "This project's newest build."
                    : null,
                onChanged: (path) => settings.update((s) => s.lastIpa = path),
              ),
              if (latest != null && settings.lastIpa != latest)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: XButton(
                    key: const ValueKey('use-newest-ipa'),
                    label:
                        "Use this project's newest build "
                        '(${p.basename(latest)})',
                    icon: Icons.history,
                    variant: XButtonVariant.text,
                    onPressed: () => settings.update((s) => s.lastIpa = latest),
                  ),
                ),
              const SizedBox(height: XSpace.s3),
              XFilePickerField(
                label: 'Developer disk image folder (iOS 15/16, optional)',
                hint:
                    'DeveloperDiskImage.dmg + .signature from your own '
                    "Xcode's DeviceSupport, directly or in version folders "
                    'such as 16.4.',
                value: settings.ddiDirectory,
                onChanged: (path) =>
                    settings.update((s) => s.ddiDirectory = path),
              ),
              const SizedBox(height: XSpace.s3),
              Wrap(
                spacing: XSpace.s2,
                runSpacing: XSpace.s2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    label: const Text('Open after install'),
                    selected: _launch,
                    onSelected: (v) => setState(() => _launch = v),
                  ),
                  XButton(
                    label: 'Sign & install',
                    icon: Icons.install_mobile,
                    loading: running && _install!.title == 'Install',
                    loadingLabel: 'Installingâ€¦',
                    disabledReason: teamKey ?? 'Choose an .ipa file first.',
                    onPressed:
                        teamKey != null || settings.lastIpa == null || running
                        ? null
                        : () => setState(
                            () => _install = services.jobs.run(
                              'Install',
                              XcrossCommands.install(
                                settings.lastIpa!,
                                udid: settings.udid,
                                ddi: settings.ddiDirectory,
                                launch: _launch,
                              ),
                              structured: true,
                            ),
                          ),
                  ),
                  XButton(
                    label: 'Sign only (.ipa)',
                    icon: Icons.draw_outlined,
                    variant: XButtonVariant.secondary,
                    loading: running && _install!.title == 'Sign only',
                    loadingLabel: 'Signingâ€¦',
                    disabledReason: 'Choose an .ipa file first.',
                    onPressed: settings.lastIpa == null || running
                        ? null
                        : () => setState(
                            () => _install = services.jobs.run(
                              'Sign only',
                              XcrossCommands.sign(
                                settings.lastIpa!,
                                udid: settings.udid,
                              ),
                            ),
                          ),
                  ),
                ],
              ),
              if (_install != null) ...[
                const SizedBox(height: XSpace.s3),
                JobPanel(job: _install!, consoleHeight: 200),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// The apps installed on the selected iPhone, a page at a time, with search.
class InstalledAppsCard extends StatefulWidget {
  const InstalledAppsCard({super.key});

  /// Apps shown per page.
  static const pageSize = 10;

  @override
  State<InstalledAppsCard> createState() => _InstalledAppsCardState();
}

class _InstalledAppsCardState extends State<InstalledAppsCard> {
  static const _rowHeight = 56.0;

  List<InstalledApp>? _apps;
  Job? _appsJob;
  bool _loading = false;

  /// The iPhone [_apps] came from.
  String? _appsFor;
  int _page = 0;
  String _query = '';
  final _search = TextEditingController();

  /// The app whose details are being read.
  String? _reading;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = Services.of(context);
    final udid = services.settings.udid;
    final future = services.jobs.collect(
      'List apps',
      XcrossCommands.appList(udid: udid),
    );
    setState(() {
      _appsJob = null;
      _apps = null;
      _loading = true;
    });
    final (job, events) = await future;
    if (!mounted) return;
    setState(() {
      _loading = false;
      _appsJob = job;
      _appsFor = udid;
      _page = 0;
      _apps = events.whereType<InstalledApp>().toList()
        ..sort(
          (a, b) => (a.name ?? a.bundleId).toLowerCase().compareTo(
            (b.name ?? b.bundleId).toLowerCase(),
          ),
        );
    });
  }

  Future<void> _details(InstalledApp app) async {
    final services = Services.of(context);
    setState(() => _reading = app.bundleId);
    final (job, events) = await services.jobs.collect(
      'App info',
      XcrossCommands.appInfo(app.bundleId, udid: services.settings.udid),
    );
    if (!mounted) return;
    setState(() => _reading = null);
    final info = events.whereType<AppInfo>().firstOrNull;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(app.name ?? app.bundleId),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: info != null
                ? AppInfoView(info: info)
                : JobDiagnostics(job: job),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  List<InstalledApp> _matching(List<InstalledApp> apps) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return apps;
    return [
      for (final app in apps)
        if ((app.name ?? '').toLowerCase().contains(query) ||
            app.bundleId.toLowerCase().contains(query))
          app,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        // The list belongs to one iPhone: another one needs a new list.
        if (_apps != null && _appsFor != settings.udid) {
          _apps = null;
          _appsJob = null;
          _query = '';
          _search.clear();
        }
        final apps = _apps;
        final loading = _loading;
        return XCard(
          title: 'Installed apps',
          subtitle: apps == null
              ? 'The apps you installed on the iPhone.'
              : '${apps.length} ${apps.length == 1 ? 'app' : 'apps'} on the '
                    'iPhone.',
          trailing: XButton(
            label: apps == null ? 'Load apps' : 'Reload',
            icon: apps == null ? Icons.apps : Icons.refresh,
            variant: XButtonVariant.secondary,
            loading: loading,
            loadingLabel: 'Loadingâ€¦',
            onPressed: _load,
          ),
          child: apps == null
              ? (loading
                    ? const LinearProgressIndicator()
                    : const XNote(
                        'Load the list to see the apps on the selected '
                        'iPhone.',
                      ))
              : apps.isEmpty
              ? (_appsJob != null
                    ? JobDiagnostics(job: _appsJob!)
                    : const XNote('No apps found.'))
              : _list(context, apps),
        );
      },
    );
  }

  Widget _list(BuildContext context, List<InstalledApp> apps) {
    final c = XTheme.of(context).colors;
    final matching = _matching(apps);
    const size = InstalledAppsCard.pageSize;
    final pages = matching.isEmpty ? 1 : (matching.length + size - 1) ~/ size;
    final page = _page.clamp(0, pages - 1);
    final start = page * size;
    final shown = matching.skip(start).take(size).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('apps-search'),
          controller: _search,
          style: XType.body,
          decoration: InputDecoration(
            labelText: 'Search apps',
            hintText: 'Name or bundle ID',
            prefixIcon: const Icon(Icons.search, size: 18),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() {
                      _search.clear();
                      _query = '';
                      _page = 0;
                    }),
                  ),
          ),
          onChanged: (text) => setState(() {
            _query = text;
            _page = 0;
          }),
        ),
        const SizedBox(height: XSpace.s3),
        // Every page is the same height, so paging never moves the page.
        SizedBox(
          height: pages > 1 ? size * _rowHeight : null,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: matching.isEmpty
                ? Padding(
                    key: const ValueKey('apps-none'),
                    padding: const EdgeInsets.symmetric(vertical: XSpace.s3),
                    child: XNote('No app matches "${_query.trim()}".'),
                  )
                : Column(
                    key: ValueKey('apps-$page-$_query'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final app in shown) _row(context, app)],
                  ),
          ),
        ),
        if (pages > 1) ...[
          const SizedBox(height: XSpace.s2),
          Row(
            children: [
              Text(
                '${start + 1}â€“${start + shown.length} of ${matching.length}',
                key: const ValueKey('apps-range'),
                style: XType.support.copyWith(color: c.textSecondary),
              ),
              const Spacer(),
              IconButton(
                key: const ValueKey('apps-previous'),
                tooltip: 'Previous page',
                icon: const Icon(Icons.chevron_left),
                onPressed: page == 0
                    ? null
                    : () => setState(() => _page = page - 1),
              ),
              Text('Page ${page + 1} of $pages', style: XType.support),
              IconButton(
                key: const ValueKey('apps-next'),
                tooltip: 'Next page',
                icon: const Icon(Icons.chevron_right),
                onPressed: page >= pages - 1
                    ? null
                    : () => setState(() => _page = page + 1),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, InstalledApp app) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final name = app.name ?? app.bundleId;
    final version = [
      if (app.version != null) app.version!,
      if (app.build != null && app.build != app.version) '(${app.build})',
    ].join(' ');
    return Container(
      height: _rowHeight,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: c.primary.withValues(alpha: 0.15),
            child: Text(
              name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: XType.support.copyWith(color: c.primary),
            ),
          ),
          const SizedBox(width: XSpace.s3),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: XType.body.copyWith(color: c.textPrimary),
                ),
                Text(
                  [app.bundleId, if (version.isNotEmpty) version].join(' Â· '),
                  overflow: TextOverflow.ellipsis,
                  style: XType.support.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          XButton(
            label: 'App info',
            variant: XButtonVariant.text,
            loading: _reading == app.bundleId,
            loadingLabel: 'Readingâ€¦',
            onPressed: _reading != null ? null : () => _details(app),
          ),
          XButton(
            label: 'Logs',
            variant: XButtonVariant.text,
            onPressed: () {
              services.settings.update((s) => s.logApp = app.bundleId);
              services.app.go(Destination.logs);
            },
          ),
        ],
      ),
    );
  }
}
