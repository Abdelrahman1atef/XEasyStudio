import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/product.dart';
import '../../src/setup/setup_tools.dart';
import '../../src/setup/xip_finder.dart';
import '../../src/state/job.dart' show JobStatus;
import '../../src/state/requirements.dart';
import '../common/job_views.dart';
import '../common/project_folder.dart';
import '../common/toolchain_install.dart' show xcodeDownloadUrl;
import '../devices/developer_mode_hint.dart';
import '../signing/signing_page.dart';
import 'help_links.dart';
import 'tools_panel.dart';
// then the steps only the user can do (Apple's Xcode file and team key, the
// phone, the project). It opens at first launch and while something required
// is missing, from the "Setup incomplete" chip, Overview and Ctrl+K, and the
// same view sits in Settings.

/// Setup, opened on first use, for required problems, or manually.
Future<void> showRequirementsChecklist(BuildContext context) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: const Text('Set up $productName'),
            automaticallyImplyLeading: false,
            actions: [
              Builder(
                builder: (context) => XButton(
                  label: 'Close',
                  variant: XButtonVariant.text,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: XSpace.s3),
            ],
          ),
          body: const SingleChildScrollView(
            padding: EdgeInsets.all(XSpace.s4),
            child: RequirementsChecklist(),
          ),
        ),
      ),
    );

String requirementTitle(RequirementId id) => switch (id) {
  RequirementId.engine => 'xcross engine',
  RequirementId.hostTools => 'Host tools',
  RequirementId.flutterSdk => 'Flutter SDK',
  RequirementId.xcodeSdk => 'Xcode SDK',
  RequirementId.teamKey => 'Team key',
  RequirementId.iphone => 'iPhone',
  RequirementId.project => 'Project',
};

/// What [id] is, for this host: Linux has no Visual Studio step.
String requirementWhat(RequirementId id, {bool windows = true}) => switch (id) {
  RequirementId.engine =>
    'The free, open-source program that builds your app. $productName '
        'installs it for you.',
  RequirementId.hostTools =>
    windows
        ? 'The tools xcross needs on your computer: Swift, LLVM, Python '
              '(with pymobiledevice3) and the Visual Studio build tools.'
        : 'The tools xcross needs on your computer: Swift, LLVM and Python '
              '(with pymobiledevice3).',
  RequirementId.flutterSdk =>
    'The version xcross uses to build a Flutter project.',
  RequirementId.xcodeSdk =>
    'The Apple files the build needs. You get them from Apple; $productName '
        'does not include them.',
  RequirementId.teamKey =>
    'A key from App Store Connect that $productName signs your app with. '
        'Needs a paid Apple Developer Program membership.',
  RequirementId.iphone => 'The device you will run your app on.',
  RequirementId.project => "Your app's folder. You can change it later.",
};

String stateWord(RequirementState state) => switch (state) {
  RequirementState.ready => 'Ready',
  RequirementState.missing => 'Missing',
  RequirementState.checking => 'Checkingâ€¦',
  RequirementState.working => 'Workingâ€¦',
  RequirementState.needsYou => 'Needs you',
  RequirementState.failed => 'Did not work',
};

XStatus _status(RequirementState state) => switch (state) {
  RequirementState.ready => XStatus.ready,
  RequirementState.missing => XStatus.warning,
  RequirementState.checking || RequirementState.working => XStatus.running,
  RequirementState.needsYou => XStatus.warning,
  RequirementState.failed => XStatus.failed,
};

class RequirementsChecklist extends StatelessWidget {
  const RequirementsChecklist({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final requirements = services.requirements;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([requirements, services.licence]),
      builder: (context, _) {
        final ready = requirements.allRequiredReady;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Get ready to build for iPhone', style: XType.title),
            const SizedBox(height: XSpace.s1),
            Text(
              ready
                  ? 'Everything is ready. You can build and run your app.'
                  : 'Click Install to download and install every tool that '
                        'is ticked. Then finish the Apple steps below.',
              key: const ValueKey('requirements-summary'),
              style: XType.body.copyWith(
                color: ready ? c.success : c.textSecondary,
              ),
            ),
            const SizedBox(height: XSpace.s4),
            Text('1. Tools', style: XType.section),
            const SizedBox(height: XSpace.s2),
            const ToolsPanel(),
            const SizedBox(height: XSpace.s4),
            Text('2. Apple steps', style: XType.section),
            Text(
              'Only you can do these: Apple needs your own account.',
              style: XType.support.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: XSpace.s2),
            for (final id in const [RequirementId.xcodeSdk, RequirementId.teamKey])
              _RowCard(row: requirements.row(id)),
            const SizedBox(height: XSpace.s2),
            Text('3. Your iPhone and project', style: XType.section),
            Text(
              'Optional now: a phone is only needed to run your app on it.',
              style: XType.support.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: XSpace.s2),
            for (final id in const [RequirementId.iphone, RequirementId.project])
              _RowCard(row: requirements.row(id)),
          ],
        );
      },
    );
  }
}

/// Why the Xcode SDK cannot be installed yet, or null. xcross unpacks it
/// with the engine and the Swift toolchain, so both come first.
String? _sdkWaitsFor(
  StudioServices services,
  RequirementsController controller,
) {
  if (controller.readiness.cliVersion == null) {
    return 'Install the engine first (Tools above).';
  }
  final setup = services.setup;
  if (!setup.windows) return null;
  final swift = setup.status(SetupToolId.swift);
  if (swift.busy) return 'Wait until Swift is installed (Tools above).';
  return switch (swift.phase) {
    ToolPhase.missing || ToolPhase.failed || ToolPhase.cancelled =>
      'Install Swift first (Tools above): xcross needs it to unpack the SDK.',
    _ => null,
  };
}

class _RowCard extends StatelessWidget {
  const _RowCard({required this.row});

  final Requirement row;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final controller = services.requirements;
    final c = XTheme.of(context).colors;
    final id = row.id;
    final job = controller.jobOf(id);
    final helpUrl = row.ready ? null : requirementHelpUrl(id);
    return Padding(
      key: ValueKey('requirement-${id.name}'),
      padding: const EdgeInsets.only(bottom: XSpace.s3),
      child: XCard(
        title: requirementTitle(id),
        subtitle: requirementWhat(id, windows: controller.windows),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (row.optional) ...[
              Text('Optional', style: XType.support),
              const SizedBox(width: XSpace.s2),
            ],
            XStatusBadge(
              status: _status(row.state),
              label: stateWord(row.state),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (row.detail != null)
              Text(
                row.detail!,
                style: XType.body.copyWith(color: c.textSecondary),
              ),
            const SizedBox(height: XSpace.s2),
            _body(context, services, controller),
            if (helpUrl != null) ...[
              const SizedBox(height: XSpace.s2),
              XButton(
                label: 'Read this setup step',
                variant: XButtonVariant.text,
                icon: Icons.open_in_new,
                onPressed: () => services.launcher.openUrl(helpUrl),
              ),
            ],
            if (job != null &&
                (job.isRunning || job.status != JobStatus.succeeded)) ...[
              const SizedBox(height: XSpace.s2),
              JobPanel(job: job, consoleHeight: 140),
            ],
          ],
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    StudioServices services,
    RequirementsController controller,
  ) {
    final busy = row.state == RequirementState.working;
    switch (row.id) {
      case RequirementId.xcodeSdk:
        final settings = services.settings;
        final xip = settings.xcodeXip;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const XNote(
              'Download the Xcode.xip file from Apple\'s developer site (you '
              'sign in with your Apple Developer account), then choose it '
              'here. It is large, so download it on a stable connection. '
              '$productName finds it in your Downloads folder by itself.',
            ),
            if (xip == null && !row.ready) const _XipOffer(),
            const SizedBox(height: XSpace.s2),
            XFilePickerField(
              label: 'Xcode.xip',
              directory: false,
              extensions: const ['xip'],
              value: xip,
              onChanged: (path) => settings.update((s) => s.xcodeXip = path),
            ),
            const SizedBox(height: XSpace.s2),
            // Rebuilt with the tools list: the SDK waits for Swift.
            ListenableBuilder(
              listenable: services.setup,
              builder: (context, _) {
                final waitFor = _sdkWaitsFor(services, controller);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: XSpace.s2,
                      runSpacing: XSpace.s2,
                      children: [
                        XButton(
                          label: 'Get Xcode from Apple',
                          variant: XButtonVariant.text,
                          icon: Icons.open_in_new,
                          onPressed: () =>
                              services.launcher.openUrl(xcodeDownloadUrl),
                        ),
                        XButton(
                          key: const ValueKey('xcode-sdk-install'),
                          label: row.ready
                              ? 'Install from another xip'
                              : 'Install SDK',
                          icon: Icons.archive_outlined,
                          disabledReason:
                              waitFor ?? 'Choose your Xcode.xip first.',
                          onPressed: busy || xip == null || waitFor != null
                              ? null
                              : () async {
                                  final ok = await showXConfirmDialog(
                                    context,
                                    title: 'Install the Xcode SDK?',
                                    message:
                                        'xcross will extract the files it needs from '
                                        '$xip into its folder. This takes time and '
                                        'disk space. Nothing is sent to any server.',
                                    confirmLabel: 'Install',
                                  );
                                  if (ok) await controller.installXcodeSdk(xip);
                                },
                        ),
                        if (row.ready)
                          XButton(
                            label: 'Remove the Xcode SDK',
                            variant: XButtonVariant.text,
                            onPressed: busy
                                ? null
                                : () async {
                                    final ok = await showXConfirmDialog(
                                      context,
                                      title: 'Remove the Xcode SDK?',
                                      message:
                                          'xcross will delete the installed SDK from '
                                          'its folder. You can install it again from '
                                          'an xip.',
                                      confirmLabel: 'Remove',
                                      destructive: true,
                                    );
                                    if (ok) await controller.removeXcodeSdk();
                                  },
                          ),
                      ],
                    ),
                    if (waitFor != null && !row.ready) ...[
                      const SizedBox(height: XSpace.s1),
                      XNote(
                        waitFor,
                        key: const ValueKey('xcode-sdk-waits'),
                        icon: Icons.info_outline,
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        );
      case RequirementId.teamKey:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const XNote(
              'Create the key as the Account Holder or an Admin, under Users '
              'and Access â†’ Integrations â†’ App Store Connect API â†’ Team Keys, '
              'with Admin or App Manager access. Apple lets you download the '
              '.p8 only once. Signing in with a team key is free. The key '
              'stays on your computer in protected storage and is never sent '
              'to our servers.',
            ),
            const SizedBox(height: XSpace.s2),
            if (!row.ready) const SigningForm(),
            if (row.ready)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: XButton(
                  label: 'Remove the team key',
                  variant: XButtonVariant.text,
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await showXConfirmDialog(
                            context,
                            title: 'Remove the team key?',
                            message:
                                'The saved key is deleted from this computer. '
                                'Your Apple account and the key in App Store '
                                'Connect are not affected.',
                            confirmLabel: 'Remove',
                            destructive: true,
                          );
                          if (ok) await controller.removeTeamKey();
                        },
                ),
              ),
          ],
        );
      case RequirementId.iphone:
        final devices = services.devices;
        final list = devices.devices ?? const [];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DeveloperModeHint(devices: devices.devices),
            const SizedBox(height: XSpace.s2),
            if (list.isEmpty)
              const XNote(
                'No iPhone found. Connect it with a USB cable, unlock it and '
                'tap Trust.',
              )
            else
              for (final device in list)
                InkWell(
                  onTap: () =>
                      services.settings.update((s) => s.udid = device.udid),
                  child: XCheckRow(
                    status: device.udid == devices.selected?.udid
                        ? XStatus.ready
                        : XStatus.idle,
                    label: device.name,
                    detail:
                        'iOS ${device.osVersion ?? '?'}'
                        '${device.legacy ? ' Â· release/profile only' : ''}',
                  ),
                ),
            const SizedBox(height: XSpace.s2),
            Wrap(
              spacing: XSpace.s2,
              runSpacing: XSpace.s2,
              children: [
                XButton(
                  label: 'Refresh',
                  icon: Icons.refresh,
                  variant: XButtonVariant.secondary,
                  loading: devices.refreshing,
                  loadingLabel: 'Lookingâ€¦',
                  onPressed: controller.readiness.cliVersion == null
                      ? null
                      : devices.refresh,
                  disabledReason: 'Install the engine first (Tools above).',
                ),
                if (controller.windows)
                  XButton(
                    label: 'Open Apple Devices in the Microsoft Store',
                    variant: XButtonVariant.text,
                    icon: Icons.open_in_new,
                    onPressed: () => services.launcher.openUrl(
                      'https://apps.microsoft.com/detail/9np83lwlpz9k',
                    ),
                  ),
                XButton(
                  label: 'Prepare the USB tunnel (iOS 17 or later)',
                  variant: XButtonVariant.text,
                  onPressed: controller.readiness.cliVersion == null
                      ? null
                      : () => services.jobs.run('Tunnel', XcrossCommands.tunnel()),
                  disabledReason: 'Install the engine first (Tools above).',
                ),
              ],
            ),
          ],
        );
      case RequirementId.project:
        final settings = services.settings;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProjectPathField(),
            if (settings.projectPath != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: XButton(
                  label: 'Clear',
                  variant: XButtonVariant.text,
                  onPressed: () => settings.update((s) => s.projectPath = null),
                ),
              ),
          ],
        );
      case RequirementId.engine ||
          RequirementId.hostTools ||
          RequirementId.flutterSdk:
        // These are rows of the tools list (spec 045).
        return const SizedBox.shrink();
    }
  }
}

/// "Found `Xcode_<version>.xip` in Downloads. Use it" (spec 045).
class _XipOffer extends StatefulWidget {
  const _XipOffer();

  @override
  State<_XipOffer> createState() => _XipOfferState();
}

class _XipOfferState extends State<_XipOffer> {
  late final Future<List<File>> _found = () async {
    try {
      return xcodeXipsIn(await downloadsFolder());
    } on Object {
      return const <File>[];
    }
  }();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return FutureBuilder<List<File>>(
      future: _found,
      builder: (context, snapshot) {
        final found = snapshot.data ?? const <File>[];
        if (found.isEmpty) return const SizedBox.shrink();
        final xip = found.first;
        return Padding(
          padding: const EdgeInsets.only(top: XSpace.s2),
          child: Row(
            key: const ValueKey('xip-offer'),
            children: [
              const Icon(Icons.inventory_2_outlined, size: 18),
              const SizedBox(width: XSpace.s2),
              Expanded(
                child: Text(
                  'Found ${p.basename(xip.path)} in your Downloads folder.',
                  style: XType.body,
                ),
              ),
              XButton(
                label: 'Use it',
                icon: Icons.check,
                variant: XButtonVariant.secondary,
                onPressed: () =>
                    services.settings.update((s) => s.xcodeXip = xip.path),
              ),
            ],
          ),
        );
      },
    );
  }
}
