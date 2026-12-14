import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/licence/entitlements.dart';
import '../../src/licence/licence_controller.dart';
import '../../src/licence/licence_models.dart';
import '../../src/licence/licence_state.dart';
import '../../src/product.dart';

/// Whole days from [now] to [end], rounded up; never negative.
int daysLeft(DateTime end, DateTime now) {
  final left = end.difference(now);
  if (left.isNegative) return 0;
  return (left.inHours / 24).ceil();
}

/// The line shown instead of trial, upgrade and price messages while the
/// global Pro campaign is running (spec 046 Â§2.2). It promises no end date.
const campaignLine =
    '$productName Pro is available for free during our early-access period. '
    'Explore every feature with no payment required.';

/// The campaign line, plus the end only when the server announced one.
String campaignSummary(EffectiveLicence licence) =>
    campaignLineEnding(licence.endsAt);

/// [campaignLine] and, only when [endsAt] is given, the announced end.
String campaignLineEnding(DateTime? endsAt) => endsAt == null
    ? campaignLine
    : '$campaignLine Early access ends ${day(endsAt)}.';
String licenceBadgeLabel(EffectiveLicence licence, DateTime now) =>
    licence.campaign ? 'Pro: early access' : _licenceBadgeLabel(licence, now);

String _licenceBadgeLabel(
  EffectiveLicence licence,
  DateTime now,
) => switch (licence.state) {
  LicenceState.developer => 'Developer build',
  LicenceState.trial =>
    licence.endsAt == null
        ? 'Trial'
        : 'Trial: ${daysLeft(licence.endsAt!, now)} days left',
  LicenceState.pro => 'Pro',
  LicenceState.team => 'Team',
  LicenceState.offline =>
    'Offline: ${licence.windowLeft == null ? 0 : licence.windowLeft!.inMinutes} min left',
  LicenceState.lapsed ||
  LicenceState.offlineLocked => licence.viaFallback ? 'Pro' : 'Free',
  LicenceState.free => 'Free',
};

XStatus licenceBadgeStatus(EffectiveLicence licence) => switch (licence.state) {
  LicenceState.free => XStatus.idle,
  LicenceState.offline => XStatus.warning,
  LicenceState.lapsed || LicenceState.offlineLocked =>
    licence.viaFallback ? XStatus.ready : XStatus.warning,
  _ => XStatus.ready,
};

/// One sentence for the card: the plan, and why when it is not what the
String licenceSummary(EffectiveLicence licence, DateTime now) {
  if (licence.campaign) return campaignSummary(licence);
  final ends = licence.endsAt == null ? null : day(licence.endsAt!);
  final fallback = licence.fallbackThrough == null
      ? null
      : day(licence.fallbackThrough!);
  final base = switch (licence.state) {
    LicenceState.developer =>
      'Developer build: everything is unlocked and no licence is checked.',
    LicenceState.trial =>
      'Trial: ${licence.endsAt == null ? '' : '${daysLeft(licence.endsAt!, now)} days left, ends $ends. '}'
          'Everything is unlocked.',
    LicenceState.pro => ends == null ? 'Pro.' : 'Pro until $ends.',
    LicenceState.team => ends == null ? 'Team.' : 'Team until $ends.',
    LicenceState.offline =>
      'Offline: reconnect within '
          '${licence.windowLeft!.inMinutes} minutes to keep working.',
    LicenceState.offlineLocked =>
      'Studio needs an internet connection. Reconnect and your plan is '
          'back, with no need to enter the key again.',
    LicenceState.lapsed => switch (licence.reason) {
      LicenceReason.trialEnded =>
        'Your trial ended. Buy a pass to keep using Pro.',
      LicenceReason.revoked =>
        'This key was revoked, for example after a refund.',
      LicenceReason.invalid =>
        'This key is no longer valid. If you bought a pass, enter the new key '
            'from your email.',
      LicenceReason.limitReached =>
        'This key is in use on all the machines it allows. Release it on '
            'another machine, then check again.',
      _ =>
        ends == null
            ? 'Your pass ended. Buy a pass to unlock Pro again.'
            : 'Your pass ended on $ends. Buy a pass to unlock Pro again.',
    },
    LicenceState.free => switch (licence.reason) {
      LicenceReason.otherStore =>
        'Free: this key belongs to a previous store. Contact support for a '
            'new key.',
      LicenceReason.notConfigured =>
        'Free: this build has no licence service, so keys cannot be checked.',
      LicenceReason.unknownProduct =>
        'Free: this key is for a product this version of Studio does not '
            'know.',
      _ =>
        'Free: setup, devices, installing apps, logs, crash reports and '
            'team-key sign-in. Pro adds Build & Run, release and TestFlight, '
            'icons and splash, and the project tools.',
    },
  };
  if (licence.viaFallback && fallback != null) {
    return '$base Pro stays on for Studio versions released up to $fallback.';
  }
  if (!licence.viaFallback &&
      fallback != null &&
      licence.tier == Tier.free &&
      licence.state != LicenceState.free) {
    return '$base This version was released after $fallback, the end of '
        'your paid time. An active pass, or an earlier version, keeps Pro.';
  }
  return base;
}

/// Why a Pro action is disabled, or `null` when the plan allows it
String? proReason(LicenceController licence, ProFeature feature) =>
    licence.allows(feature)
    ? null
    : licence.config.accountConfigured
    ? 'Needs Pro. Buy a pass or enter a licence key in Settings.'
    : 'Needs Pro. Start the 14-day trial or enter a licence key in Settings.';

/// The Pro banner on a locked page: what is locked and the two ways in
class ProUpgradeCallout extends StatelessWidget {
  const ProUpgradeCallout({super.key, required this.feature, this.what});

  final ProFeature feature;

  /// What the page does, for the title ("Build & Run").
  final String? what;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final licence = services.licence;
    return ListenableBuilder(
      listenable: licence,
      builder: (context, _) {
        if (licence.allows(feature)) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: XSpace.s3),
          child: XCallout(
            title: '${what ?? 'This page'} needs Pro',
            children: [
              const XNote(
                'You can look around and see the current state. Actions '
                'unlock with the 14-day trial or a pass. Nothing you made is '
                'changed or hidden.',
              ),
              const SizedBox(height: XSpace.s2),
              Wrap(
                spacing: XSpace.s2,
                runSpacing: XSpace.s2,
                children: [
                  if (!licence.config.accountConfigured)
                    XButton(
                      label: 'Start the 14-day trial',
                      icon: Icons.mail_outline,
                      onPressed: licence.configured
                          ? () => showTrialDialog(context)
                          : null,
                      disabledReason: 'This build has no licence service.',
                    ),
                  XButton(
                    label: 'Enter a licence key',
                    variant: XButtonVariant.secondary,
                    onPressed: () => services.app.go(Destination.settings),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
Future<void> showTrialDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) =>
      Services(services: Services.of(context), child: const _TrialDialog()),
);

class _TrialDialog extends StatefulWidget {
  const _TrialDialog();

  @override
  State<_TrialDialog> createState() => _TrialDialogState();
}

class _TrialDialogState extends State<_TrialDialog> {
  final _email = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final licence = Services.of(context).licence;
    final started = await licence.startTrial(_email.text);
    if (started && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final licence = Services.of(context).licence;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: licence,
      builder: (context, _) {
        final message = licence.message;
        return AlertDialog(
          title: const Text('Start the 14-day trial'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const XNote(
                  'No card needed. We email you a trial key; paste it into the '
                  'Licence card in Settings. One trial per email and per '
                  'computer.',
                ),
                const SizedBox(height: XSpace.s3),
                XTextField(
                  controller: _email,
                  label: 'Email',
                  prefixIcon: Icons.mail_outline,
                ),
                if (message != null && message.error) ...[
                  const SizedBox(height: XSpace.s2),
                  Text(
                    message.text,
                    style: XType.support.copyWith(color: c.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            XButton(
              label: 'Cancel',
              variant: XButtonVariant.text,
              onPressed: () => Navigator.of(context).pop(),
            ),
            XButton(
              label: 'Email me a trial key',
              loading: licence.busy,
              loadingLabel: 'Sendingâ€¦',
              onPressed: _send,
            ),
          ],
        );
      },
    );
  }
}
class LicenceCard extends StatefulWidget {
  const LicenceCard({super.key});

  @override
  State<LicenceCard> createState() => _LicenceCardState();
}

class _LicenceCardState extends State<LicenceCard> {
  final _key = TextEditingController();

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _activate(LicenceController licence) async {
    await licence.activate(_key.text);
    if (licence.hasKey && !(licence.message?.error ?? false)) _key.clear();
  }

  Future<void> _deactivate(LicenceController licence) async {
    final sure = await showXConfirmDialog(
      context,
      title: 'Deactivate this machine?',
      message:
          'Studio releases this computer from your key and goes back to Free. '
          'You can activate the key again here or on another computer.',
      confirmLabel: 'Deactivate',
      destructive: true,
    );
    if (!sure || !mounted) return;
    if (await licence.deactivate() || !mounted) return;
    final anyway = await showXConfirmDialog(
      context,
      title: 'Remove the key from this machine anyway?',
      message:
          'Studio could not reach the licence service, so this computer still '
          'uses one of the key\'s machine slots. If you remove the key now, '
          'that slot stays taken until support frees it.',
      confirmLabel: 'Remove anyway',
      destructive: true,
    );
    if (anyway) await licence.deactivate(force: true);
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final licence = services.licence;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: licence,
      builder: (context, _) {
        final now = DateTime.now().toUtc();
        final state = licence.effective;
        final developer = state.state == LicenceState.developer;
        final result = licence.lastResult;
        final message = licence.message;
        Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 150,
                child: Text(
                  label,
                  style: XType.support.copyWith(color: c.textSecondary),
                ),
              ),
              Expanded(
                child: Text(
                  value,
                  style: XType.body.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
        );
        return XCard(
          title: 'Licence',
          subtitle: licenceSummary(state, now),
          trailing: XStatusBadge(
            status: licenceBadgeStatus(state),
            label: licenceBadgeLabel(state, now),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (licence.accountEmail != null) ...[
                row('Signed in as', licence.accountEmail!),
                const SizedBox(height: XSpace.s2),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: XButton(
                    label: 'Sign out',
                    icon: Icons.logout,
                    variant: XButtonVariant.secondary,
                    onPressed: () => licence.signOutAccount(),
                  ),
                ),
                const SizedBox(height: XSpace.s3),
              ],
              if (licence.hasKey && licence.maskedKey != null) ...[
                if (result?.pcName != null) row('This PC', result!.pcName!),
                row('Key', licence.maskedKey ?? ''),
                if (result?.endsAt != null && !state.campaign)
                  row(
                    result!.status == LicenceStatus.trialing
                        ? 'Trial ends'
                        : 'Paid until',
                    day(result.endsAt!),
                  ),
                row(
                  'Last check',
                  licence.lastSuccessAt == null
                      ? 'Not checked yet'
                      : '${day(licence.lastSuccessAt!)} '
                            '${licence.lastSuccessAt!.toLocal().toIso8601String().substring(11, 16)}',
                ),
                if (state.windowLeft != null)
                  row(
                    'Offline time left',
                    '${state.windowLeft!.inMinutes} minutes',
                  ),
                if (result?.activationsAllowed != null)
                  row('Machines allowed', '${result!.activationsAllowed}'),
                const SizedBox(height: XSpace.s3),
              ],
              if (licence.moveOffer?.canMove ?? false) ...[
                XButton(
                  label: 'Move licence to this PC',
                  icon: Icons.drive_file_move_outline,
                  loading: licence.busy,
                  loadingLabel: 'Movingâ€¦',
                  onPressed: () => licence.moveToThisPc(),
                ),
                const SizedBox(height: XSpace.s3),
              ],
              if (licence.sessionOnly)
                const Padding(
                  padding: EdgeInsets.only(bottom: XSpace.s3),
                  child: XNote(
                    'This computer has no protected key storage available, so '
                    'the key is kept for this session only. Enter it again '
                    'after a restart.',
                    icon: Icons.info_outline,
                  ),
                ),
              if (licence.keyLost)
                const Padding(
                  padding: EdgeInsets.only(bottom: XSpace.s3),
                  child: XNote(
                    'Your licence key could not be read back after the last '
                    'restart. Enter it again.',
                    icon: Icons.info_outline,
                  ),
                ),
              if (!developer) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: XCredentialField(
                        controller: _key,
                        label: licence.hasKey
                            ? 'Enter a different licence key'
                            : 'Licence key',
                        helper: 'From your trial or purchase email.',
                      ),
                    ),
                    const SizedBox(width: XSpace.s2),
                    Padding(
                      padding: const EdgeInsets.only(top: XSpace.s2),
                      child: XButton(
                        label: 'Activate',
                        icon: Icons.key_outlined,
                        loading: licence.busy,
                        loadingLabel: 'Activatingâ€¦',
                        onPressed: licence.configured
                            ? () => _activate(licence)
                            : null,
                        disabledReason: 'This build has no licence service.',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: XSpace.s3),
                Wrap(
                  spacing: XSpace.s2,
                  runSpacing: XSpace.s2,
                  children: [
                    if (state.tier == Tier.free &&
                        !state.campaign &&
                        !licence.config.accountConfigured) ...[
                      XButton(
                        label: 'Start the 14-day trial',
                        icon: Icons.mail_outline,
                        variant: XButtonVariant.secondary,
                        onPressed: licence.configured
                            ? () => showTrialDialog(context)
                            : null,
                        disabledReason: 'This build has no licence service.',
                      ),
                    ],
                    if (licence.config.buyUrl != null &&
                        !state.campaign &&
                        state.state != LicenceState.team)
                      XButton(
                        label: 'Buy a pass',
                        icon: Icons.shopping_bag_outlined,
                        variant: XButtonVariant.secondary,
                        onPressed: () {
                          services.launcher.openUrl(
                            licence.config.buyUrl.toString(),
                          );
                          licence.startPurchaseWatch();
                        },
                      ),
                    if (licence.hasKey) ...[
                      XButton(
                        label: 'Check now',
                        icon: Icons.refresh,
                        variant: XButtonVariant.text,
                        loading: licence.checking,
                        loadingLabel: 'Checkingâ€¦',
                        onPressed: licence.checkNow,
                      ),
                      XButton(
                        label: 'Deactivate this machine',
                        variant: XButtonVariant.text,
                        onPressed: licence.busy
                            ? null
                            : () => _deactivate(licence),
                      ),
                    ],
                  ],
                ),
              ],
              if (message != null) ...[
                const SizedBox(height: XSpace.s3),
                Text(
                  message.text,
                  style: XType.support.copyWith(
                    color: message.error ? c.error : c.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
