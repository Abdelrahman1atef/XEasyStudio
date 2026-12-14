import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/product.dart';
import '../../src/state/job.dart';
import '../../src/state/settings.dart';
import '../../src/workbench/ide_settings.dart';
import '../common/doctor_checklist.dart';
import '../common/job_views.dart';
import '../onboarding/requirements_checklist.dart';
import '../licence/licence_views.dart';
import '../licence/licences_dialog.dart';
import '../../src/licence/entitlements.dart';

/// Settings (Â§6.7): the xcross CLI, toolchain readout, IDE integration,
/// appearance and shortcuts.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool? _sourceMode;
  Job? _update;
  Job? _ide;
  Future<Map<String, Object?>?>? _trialStatus;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    final readiness = services.readiness;
    return ListenableBuilder(
      listenable: Listenable.merge([settings, readiness, services.licence]),
      builder: (context, _) {
        final fromSource =
            _sourceMode ?? settings.invocation.executable == 'dart';
        final project = settings.projectPath;
        final ideLocked = proReason(
          services.licence,
          ProFeature.ideIntegration,
        );
        return WorkspaceLayout(
          title: 'Settings',
          children: [
            const LicenceCard(),
            if (services.trialQuota != null &&
                !services.licence.effective.campaign)
              XCard(
                title: 'Trial allowance',
                child: FutureBuilder<Map<String, Object?>?>(
                  future: _trialStatus ??= services.trialQuota!.status(),
                  builder: (context, snapshot) {
                    final remaining = snapshot.data?['remaining'];
                    final values = remaining is Map ? remaining : null;
                    final limits = snapshot.data?['limits'];
                    final max = limits is Map ? limits : null;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          values == null || max == null
                              ? 'Allowance unavailable. Check your connection and refresh.'
                              : 'Builds: ${values['build']} / ${max['build']}  Â·  Runs: ${values['run']} / ${max['run']}\n'
                                    'IPA exports: ${values['ipa']} / ${max['ipa']}  Â·  Releases: ${values['release']} / ${max['release']}',
                        ),
                        const SizedBox(height: XSpace.s2),
                        XButton(
                          label: 'Refresh allowance',
                          variant: XButtonVariant.secondary,
                          onPressed: () => setState(
                            () => _trialStatus = services.trialQuota!.status(),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            XCard(
              title: 'Editor version',
              subtitle: 'Open the code editor and workbench tools.',
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: XButton(
                  label: 'Switch to editor version',
                  icon: Icons.code,
                  variant: XButtonVariant.secondary,
                  onPressed: () =>
                      services.ide.settings.layout = WindowLayout.ide,
                ),
              ),
            ),
            XCard(
              title: 'xcross command-line tool',
              subtitle: readiness.cliVersion ?? 'Version not read yet',
              trailing: XButton(
                label: 'Check for updates',
                variant: XButtonVariant.text,
                loading: _update?.isRunning ?? false,
                loadingLabel: 'Checkingâ€¦',
                onPressed: () => setState(
                  () => _update = services.jobs.run(
                    'Update check',
                    XcrossCommands.updateCheck(),
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: Text('Installed xcross'),
                        icon: Icon(Icons.terminal),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text('Run from source'),
                        icon: Icon(Icons.code),
                      ),
                    ],
                    selected: {fromSource},
                    onSelectionChanged: (choice) {
                      setState(() => _sourceMode = choice.first);
                      settings.update((s) {
                        s.invocation =
                            choice.first && s.sourceRepository != null
                            ? XcrossInvocation.fromSource(s.sourceRepository!)
                            : const XcrossInvocation.binary();
                      });
                    },
                  ),
                  const SizedBox(height: XSpace.s3),
                  if (fromSource)
                    XFilePickerField(
                      label: '$productName repository folder',
                      hint: 'Runs: dart run <folder>/packages/xcross/bin/xcross.dart',
                      value: settings.sourceRepository,
                      onChanged: (path) => settings.update((s) {
                        s.sourceRepository = path;
                        s.invocation = path == null
                            ? const XcrossInvocation.binary()
                            : XcrossInvocation.fromSource(path);
                      }),
                    )
                  else
                    XFilePickerField(
                      label: 'xcross executable',
                      hint:
                          'Leave as "xcross" to use the one bundled with the '
                          'app, else the one on PATH.',
                      directory: false,
                      // A .bat cannot be started (the launcher refuses
                      // batch shims), so it is not offered.
                      extensions: Platform.isWindows
                          ? const ['exe']
                          : const [],
                      value: settings.invocation.executable,
                      // Re-reads which engine it is, like Requirements does.
                      onChanged: services.requirements.useEngineAt,
                    ),
                  const SizedBox(height: XSpace.s2),
                  Text(
                    'Using: ${settings.effectiveInvocation}'
                    '${settings.invocation.isDefault && settings.bundledXcross != null ? '  (bundled with the app)' : ''}',
                    style: XType.mono.copyWith(
                      color: XTheme.of(context).colors.textSecondary,
                    ),
                  ),
                  if (_update != null) ...[
                    const SizedBox(height: XSpace.s3),
                    JobConsole(job: _update!, height: 120),
                  ],
                ],
              ),
            ),
            XCard(
              title: 'Toolchain',
              subtitle: 'From "xcross flutter doctor".',
              trailing: Wrap(
                spacing: XSpace.s2,
                children: [
                  XButton(
                    label: 'Run checks',
                    icon: Icons.health_and_safety_outlined,
                    variant: XButtonVariant.secondary,
                    loading: readiness.checking,
                    loadingLabel: 'Checkingâ€¦',
                    onPressed: readiness.runDoctor,
                  ),
                ],
              ),
              child: readiness.checks.isEmpty
                  ? XNote(
                      readiness.checking
                          ? 'Checkingâ€¦'
                          : 'No checks yet. Run checks to read the Flutter '
                                'SDK, Swift, LLVM, Darwin SDK, device service '
                                'and sign-in status.',
                    )
                  : DoctorChecklist(checks: readiness.checks),
            ),
            const RequirementsChecklist(),
            XCard(
              title: 'IDE integration',
              subtitle: 'Run & Debug on the iPhone from your editor.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: XSpace.s2,
                    runSpacing: XSpace.s2,
                    children: [
                      XButton(
                        label: 'Set up VS Code',
                        icon: Icons.code,
                        variant: XButtonVariant.secondary,
                        disabledReason:
                            ideLocked ?? 'Open a Flutter project first.',
                        onPressed: project == null || ideLocked != null
                            ? null
                            : () => setState(
                                () => _ide = services.jobs.run(
                                  'VS Code',
                                  XcrossCommands.ide('vscode'),
                                  workingDirectory: project,
                                ),
                              ),
                      ),
                      XButton(
                        label: 'Set up JetBrains IDEA',
                        icon: Icons.integration_instructions_outlined,
                        variant: XButtonVariant.secondary,
                        disabledReason:
                            ideLocked ?? 'Open a Flutter project first.',
                        onPressed: project == null || ideLocked != null
                            ? null
                            : () => setState(
                                () => _ide = services.jobs.run(
                                  'JetBrains IDEA',
                                  XcrossCommands.ide('idea'),
                                  workingDirectory: project,
                                ),
                              ),
                      ),
                    ],
                  ),
                  if (_ide != null) ...[
                    const SizedBox(height: XSpace.s3),
                    JobConsole(job: _ide!, height: 120),
                  ],
                ],
              ),
            ),
            XCard(
              title: 'Appearance',
              child: SegmentedButton<ThemePreference>(
                segments: const [
                  ButtonSegment(
                    value: ThemePreference.dark,
                    label: Text('Dark'),
                    icon: Icon(Icons.dark_mode_outlined),
                  ),
                  ButtonSegment(
                    value: ThemePreference.light,
                    label: Text('Light'),
                    icon: Icon(Icons.light_mode_outlined),
                  ),
                  ButtonSegment(
                    value: ThemePreference.system,
                    label: Text('System'),
                    icon: Icon(Icons.brightness_auto_outlined),
                  ),
                ],
                selected: {settings.theme},
                onSelectionChanged: (v) =>
                    settings.update((s) => s.theme = v.first),
              ),
            ),
            const XCard(
              title: 'Keyboard shortcuts',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Shortcut('Ctrl + K', 'Quick commands'),
                  _Shortcut('Ctrl + ,', 'Settings'),
                  _Shortcut('Ctrl + L', 'Logs & Debug'),
                  _Shortcut('Ctrl + J', 'Show or hide the console'),
                  _Shortcut('Ctrl + 1 â€¦ 7', 'Sidebar destinations'),
                ],
              ),
            ),
            XCard(
              title: 'Usage tracking',
              child: const XNote(
                'After you sign in, Studio automatically records the start '
                'and result of builds, runs, IPA creation and release actions. '
                'It also records whether a signing account is saved (yes or '
                'no only). Events are linked to your Studio account and kept '
                'for up to 180 days. Apple account details, keys, project '
                'names, paths, commands and device IDs are not sent in usage '
                'events. Error reports are controlled separately below.',
              ),
            ),
            XCard(
              key: const ValueKey('settings-usage-stats'),
              title: 'Anonymous usage statistics',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Share anonymous usage statistics'),
                    value: settings.shareUsageStats,
                    onChanged: (v) =>
                        settings.update((s) => s.shareUsageStats = v),
                  ),
                  const XNote(
                    'Sent: that the app started, that a sign-in worked or '
                    'failed, which page or Pro feature was opened, whether a '
                    'build, run, IPA or release worked, how a Pro feature is '
                    'paid for (paid, trial, early access or free), the kind of '
                    'problem (never its text), the app version and your '
                    'operating system name. Never sent: your code, project '
                    'names, paths, commands, device IDs, Apple credentials, '
                    'signing keys, licence keys or error messages. While you '
                    'are signed in, the request carries your Studio sign-in, '
                    'so events can be counted per account (for example the '
                    'first successful start). Turn this off and nothing is '
                    'sent.',
                  ),
                ],
              ),
            ),
            // Error reports (owner 2026-11-11).
            XCard(
              key: const ValueKey('settings-error-reports'),
              title: 'Error reports',
              subtitle:
                  'When the app hits a problem or a build or setup fails.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SegmentedButton<ReportMode>(
                      segments: const [
                        ButtonSegment(
                          value: ReportMode.ask,
                          label: Text('Ask each time'),
                          icon: Icon(Icons.help_outline),
                        ),
                        ButtonSegment(
                          value: ReportMode.always,
                          label: Text('Always send'),
                          icon: Icon(Icons.send_outlined),
                        ),
                        ButtonSegment(
                          value: ReportMode.never,
                          label: Text('Never send'),
                          icon: Icon(Icons.block),
                        ),
                      ],
                      selected: {settings.reportMode},
                      onSelectionChanged: (v) =>
                          settings.update((s) => s.reportMode = v.first),
                    ),
                  ),
                  const SizedBox(height: XSpace.s2),
                  const XNote(
                    'A report has the error, the failed step, the last lines '
                    'of the output, the names and versions of the project\'s '
                    'native plugins, the app and engine versions and your OS, '
                    'and your account email if you are signed in. Keys, '
                    'passwords, emails in the output, your user folder and PC '
                    'name are masked. It never has your code, project files, '
                    'Apple credentials or licence key. Reports are kept 180 '
                    'days.',
                  ),
                ],
              ),
            ),
            XCard(
              title: 'About and data',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const XNote(
                    '$productName is a desktop app with a free plan and a paid '
                    'Pro plan. Its command-line engine (xcross) is open source '
                    'under AGPL-3.0. $productName is not affiliated with or '
                    'endorsed by Apple. It never downloads or ships Xcode, iOS '
                    'SDKs or developer disk images: you provide your own and '
                    'sign with your own App Store Connect team key.',
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: XButton(
                      label: 'Licences and notices',
                      variant: XButtonVariant.secondary,
                      icon: Icons.description_outlined,
                      onPressed: () => showLicencesDialog(context),
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: settings.acceptedNotice,
                    onChanged: (value) => settings.update(
                      (s) => s.acceptedNotice = value ?? false,
                    ),
                    title: const Text('I understand'),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  XNote(
                    'Settings live in ${services.host.configDirectory(Platform.environment)}. '
                    'Apple credentials are kept by xcross itself and stay on '
                    'this computer. Your licence key is kept in protected '
                    'system storage and is only sent to the licence service '
                    'to check your plan. Keys are masked in commands.',
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Shortcut extends StatelessWidget {
  const _Shortcut(this.keys, this.action);

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(keys, style: XType.mono.copyWith(color: c.textPrimary)),
          ),
          Text(action, style: XType.body.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}
