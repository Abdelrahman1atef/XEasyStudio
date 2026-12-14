import 'dart:async';

import 'package:flutter/material.dart';

import '../../design_system/components/x_button.dart';
import '../../design_system/theme/x_theme.dart';
import '../../design_system/tokens/spacing.dart';
import '../../design_system/tokens/typography.dart';
import '../../src/engine/engine_installer.dart';
import '../../src/state/requirements.dart';

/// The bar at the top of the window while a newer xcross engine is released:
/// builds and uploads wait until it is updated (one click). Hidden otherwise.
class EngineUpdateBanner extends StatelessWidget {
  const EngineUpdateBanner({
    super.key,
    required this.requirements,
    this.taskRunning = false,
  });

  final RequirementsController requirements;

  /// A build or another task is running: the engine cannot be replaced now.
  final bool taskRunning;

  @override
  Widget build(BuildContext context) {
    final r = requirements;
    final released =
        r.engineUpdate == EngineUpdateStatus.available && r.usesManagedEngine;
    if (!released) return const SizedBox.shrink();
    final colors = XTheme.of(context).colors;
    final failed = r.engineUpdateFailed && !r.engineBusy;
    final percent = r.engineFraction == null
        ? ''
        : ' ${(r.engineFraction! * 100).round()}%';
    final error = r.engineError?.trim() ?? '';
    final why = error.isEmpty
        ? ''
        : ' $error${error.endsWith('.') ? '' : '.'}';
    final text = r.engineBusy
        ? 'Updating the xcross engine…$percent'
        : failed
        ? 'The xcross engine could not be updated.$why You can keep '
              'building with the current engine and try again later.'
        : 'A new xcross engine with build fixes is ready. Builds and uploads '
              'wait until it is updated (about a minute).';
    final background = failed ? colors.error : colors.warning;
    return Material(
      key: const ValueKey('engine-update-banner'),
      color: background,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: XSpace.s4,
          vertical: XSpace.s2,
        ),
        child: Row(
          children: [
            const Icon(Icons.system_update_alt, size: 16, color: Colors.white),
            const SizedBox(width: XSpace.s2),
            Expanded(
              child: Text(
                text,
                style: XType.body.copyWith(color: Colors.white),
              ),
            ),
            const SizedBox(width: XSpace.s3),
            XButton(
              key: const ValueKey('engine-update-now'),
              label: failed ? 'Try again' : 'Update engine',
              icon: Icons.download,
              variant: XButtonVariant.secondary,
              loading: r.engineBusy,
              loadingLabel: 'Updating…',
              disabledReason:
                  'Wait for the running task to finish (or stop it).',
              onPressed: r.engineBusy || taskRunning
                  ? null
                  : () => unawaited(r.updateEngine()),
            ),
          ],
        ),
      ),
    );
  }
}
