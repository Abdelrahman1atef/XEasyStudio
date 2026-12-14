import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/components/x_button.dart';
import '../../design_system/components/x_brand.dart';
import '../../design_system/components/x_card.dart';
import '../../design_system/components/x_fields.dart';
import '../../design_system/theme/x_theme.dart';
import '../../design_system/tokens/spacing.dart';
import '../../design_system/tokens/typography.dart';
import '../../src/licence/account_controller.dart';
import '../../src/licence/campaign_status.dart';
import '../../src/licence/licence_controller.dart';
import '../../src/product.dart';
import '../licence/licence_views.dart' show campaignLineEnding;

/// Shown instead of the app until someone signs in (spec 037-A1): an email,
/// then the 6-digit code from that email. No password, no separate sign-up.
class SignInGate extends StatefulWidget {
  const SignInGate({
    super.key,
    required this.account,
    this.licence,
    this.campaign,
  });

  final AccountController account;
  final LicenceController? licence;
  /// Studio has no licence answer, so the early-access line comes from here.
  /// Null, or no answer: no line.
  final PublicCampaignController? campaign;

  @override
  State<SignInGate> createState() => _SignInGateState();
}

class _SignInGateState extends State<SignInGate> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _key = TextEditingController();
  bool _keyStep = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _email.text = widget.account.email ?? '';
    // Re-draws the Resend countdown once a second.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.account.phase == AccountPhase.codeSent) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _email.dispose();
    _code.dispose();
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    return Scaffold(
      backgroundColor: colors.canvas,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(XSpace.s6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListenableBuilder(
              listenable: widget.account,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const XBrand(size: 48, showName: true),
                  const SizedBox(height: XSpace.s6),
                  _card(context),
                  if (widget.campaign case final campaign?)
                    ListenableBuilder(
                      listenable: campaign,
                      builder: (context, _) => campaign.current.active
                          ? Padding(
                              key: const ValueKey('sign-in-campaign'),
                              padding: const EdgeInsets.only(top: XSpace.s4),
                              child: Text(
                                campaignLineEnding(campaign.current.endsAt),
                                textAlign: TextAlign.center,
                                style: XType.body.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext context) {
    final colors = XTheme.of(context).colors;
    final account = widget.account;
    final codeStep =
        account.phase == AccountPhase.codeSent ||
        (account.busy && _code.text.isNotEmpty);
    final message = account.message;
    final licence = widget.licence;
    if (_keyStep && licence != null) return _keyCard(context, licence);
    return XCard(
      title: 'Sign in to $productName',
      subtitle: codeStep
          ? 'Enter the code we emailed you.'
          : 'We email you a 6-digit code. No password.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!codeStep) ...[
            XTextField(
              controller: _email,
              label: 'Email',
              prefixIcon: Icons.mail_outline,
            ),
            const SizedBox(height: XSpace.s4),
            XButton(
              label: 'Send code',
              loading: account.busy,
              loadingLabel: 'Sendingâ€¦',
              onPressed: () => unawaited(account.sendCode(_email.text)),
            ),
          ] else ...[
            XTextField(
              controller: _code,
              label: '6-digit code',
              prefixIcon: Icons.pin_outlined,
            ),
            const SizedBox(height: XSpace.s4),
            XButton(
              label: 'Sign in',
              loading: account.busy,
              loadingLabel: 'Signing inâ€¦',
              onPressed: () => unawaited(account.verify(_code.text)),
            ),
            const SizedBox(height: XSpace.s2),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                XButton(
                  label: account.canResend
                      ? 'Resend code'
                      : 'Resend in ${account.resendWaitSeconds}s',
                  variant: XButtonVariant.text,
                  onPressed: account.canResend
                      ? () => unawaited(account.resend())
                      : null,
                ),
                XButton(
                  label: 'Use another email',
                  variant: XButtonVariant.text,
                  onPressed: account.busy ? null : account.useAnotherEmail,
                ),
              ],
            ),
          ],
          if (!codeStep && licence != null)
            XButton(
              label: 'Use a licence key',
              variant: XButtonVariant.text,
              onPressed: () => setState(() => _keyStep = true),
            ),
          if (message != null) ...[
            const SizedBox(height: XSpace.s3),
            Text(
              message.text,
              style: XType.body.copyWith(
                color: message.error ? colors.error : colors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _keyCard(BuildContext context, LicenceController licence) {
    final colors = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: licence,
      builder: (context, _) {
        final message = licence.message;
        return XCard(
          title: 'Use a licence key',
          subtitle: 'The key from your trial or purchase email.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              XCredentialField(
                controller: _key,
                label: 'Licence key',
                helper: 'It stays on this computer.',
              ),
              const SizedBox(height: XSpace.s4),
              XButton(
                label: 'Activate',
                loading: licence.busy,
                loadingLabel: 'Activatingâ€¦',
                onPressed: () => unawaited(licence.activate(_key.text)),
              ),
              XButton(
                label: 'Sign in with email instead',
                variant: XButtonVariant.text,
                onPressed: () => setState(() => _keyStep = false),
              ),
              if (licence.moveOffer?.canMove ?? false)
                XButton(
                  label: 'Move licence to this PC',
                  loading: licence.busy,
                  loadingLabel: 'Movingâ€¦',
                  onPressed: () => unawaited(licence.moveToThisPc()),
                ),
              if (message != null) ...[
                const SizedBox(height: XSpace.s3),
                Text(
                  message.text,
                  style: XType.body.copyWith(
                    color: message.error ? colors.error : colors.textSecondary,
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
