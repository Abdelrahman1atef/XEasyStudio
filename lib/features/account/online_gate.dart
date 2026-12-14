import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/components/x_button.dart';
import '../../design_system/components/x_brand.dart';
import '../../design_system/components/x_card.dart';
import '../../design_system/theme/x_theme.dart';
import '../../design_system/tokens/spacing.dart';
import '../../design_system/tokens/typography.dart';
import '../../src/licence/licence_controller.dart';
import '../../src/licence/licence_state.dart';
import '../../src/product.dart';
/// the launch check is answered, a banner shows when the connection drops,
/// and Studio locks when it has been offline for longer than the window.
/// The shell stays mounted under the lock, so running jobs and what is on
/// screen are kept; projects are local files, so nothing is lost.
class OnlineGate extends StatelessWidget {
  const OnlineGate({super.key, required this.licence, required this.child});

  final LicenceController licence;

  /// The app, built only once the launch check has been answered.
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: licence,
    builder: (context, _) {
      final status = licence.online;
      if (status == OnlineStatus.checking ||
          status == OnlineStatus.needsInternet) {
        return NeedsInternetScreen(licence: licence);
      }
      return Stack(
        children: [
          Positioned.fill(
            child: Column(
              children: [
                if (status == OnlineStatus.offlineBanner)
                  OfflineBanner(minutesLeft: licence.onlineMinutesLeft ?? 0)
                else
                  const SizedBox.shrink(),
                Expanded(child: child),
              ],
            ),
          ),
          if (status == OnlineStatus.locked)
            Positioned.fill(child: NeedsInternetScreen(licence: licence)),
        ],
      );
    },
  );
}

/// "Offline: reconnect within 30 minutes to keep working."
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({super.key, required this.minutesLeft});

  final int minutesLeft;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    return Material(
      color: colors.error,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: XSpace.s4,
          vertical: XSpace.s2,
        ),
        child: Row(
          children: [
            const Icon(Icons.wifi_off, size: 16, color: Colors.white),
            const SizedBox(width: XSpace.s2),
            Expanded(
              child: Text(
                'Offline: reconnect within $minutesLeft minutes to keep '
                'working. Running jobs will finish.',
                key: const ValueKey('offline-banner'),
                style: XType.body.copyWith(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The full-screen "needs an internet connection" (also while checking).
class NeedsInternetScreen extends StatelessWidget {
  const NeedsInternetScreen({super.key, required this.licence});

  final LicenceController licence;

  @override
  Widget build(BuildContext context) {
    final colors = XTheme.of(context).colors;
    final checking =
        licence.checking || licence.online == OnlineStatus.checking;
    final locked = licence.online == OnlineStatus.locked;
    return Scaffold(
      backgroundColor: colors.canvas,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(XSpace.s6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: XCard(
              title: licence.serviceResponded
                  ? '$productName could not verify your licence'
                  : '$productName needs an internet connection',
              subtitle: licence.online == OnlineStatus.checking
                  ? 'Checking your sign-in and licenceâ€¦'
                  : licence.serviceResponded
                  ? licence.serviceFailureMessage!
                  : locked
                  ? 'You have been offline for more than 30 minutes. Your '
                        'projects are safe. Reconnect to keep working.'
                  : 'Connect to the internet, then try again.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: XBrand(showName: true),
                  ),
                  const SizedBox(height: XSpace.s4),
                  XButton(
                    key: const ValueKey('online-retry'),
                    label: 'Retry',
                    loading: checking,
                    loadingLabel: 'Checkingâ€¦',
                    onPressed: () => unawaited(licence.checkNow()),
                  ),
                  const SizedBox(height: XSpace.s3),
                  Text(
                    'If you use a proxy or a firewall, allow $productName to '
                    'reach the internet.',
                    style: XType.body.copyWith(color: colors.textSecondary),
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
