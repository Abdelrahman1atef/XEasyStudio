import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/product.dart';
import '../../src/setup/studio_updater.dart';

/// spec 045 (D4): a slim bar while a newer XEasy Studio is published. One
/// click downloads it, checks it, and lets its installer update the app.
class StudioUpdateBanner extends StatelessWidget {
  const StudioUpdateBanner({super.key, required this.updater});

  final StudioUpdater? updater;

  @override
  Widget build(BuildContext context) {
    final u = updater;
    if (u == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final release = u.available;
        if (release == null) return const SizedBox.shrink();
        final c = XTheme.of(context).colors;
        final percent = u.progress?.fraction == null
            ? ''
            : ' ${(u.progress!.fraction! * 100).round()}%';
        final text = u.busy
            ? '${u.progress?.detail ?? 'Updating…'}$percent'
            : u.error ??
                  (u.installsItself
                      ? '$productName ${release.version} is ready (you have '
                            '${u.currentVersion}). Update in one click; the '
                            'app reopens by itself.'
                      : '$productName ${release.version} is ready (you have '
                            '${u.currentVersion}). Download it from the '
                            'website.');
        return Container(
          key: const ValueKey('studio-update-banner'),
          width: double.infinity,
          color: c.surfaceElevated,
          padding: const EdgeInsets.symmetric(
            horizontal: XSpace.s4,
            vertical: XSpace.s2,
          ),
          child: Row(
            children: [
              Icon(Icons.system_update_alt, size: 18, color: c.primary),
              const SizedBox(width: XSpace.s2),
              Expanded(
                child: Text(
                  text,
                  style: XType.body.copyWith(
                    color: u.error != null && !u.busy ? c.error : c.textPrimary,
                  ),
                ),
              ),
              if (u.busy)
                XButton(
                  label: 'Stop',
                  variant: XButtonVariant.text,
                  onPressed: u.cancel,
                )
              else
                XButton(
                  key: const ValueKey('studio-update-now'),
                  label: u.error != null
                      ? 'Try again'
                      : u.installsItself
                      ? 'Update now'
                      : 'Download',
                  icon: Icons.download,
                  onPressed: u.install,
                ),
            ],
          ),
        );
      },
    );
  }
}
