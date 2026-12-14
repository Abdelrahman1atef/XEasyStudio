import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/product.dart';
// engine's source is, the engine's AGPL-3.0 text and the notices shipped with
// the app. Reads the files `tool/package.dart` puts next to the app.

/// Corresponding source of the bundled xcross engine, including our changes.
const engineSourceUrl = 'https://github.com/Abdelrahman1atef/xcross-studio';

/// The upstream project the engine is a fork of.
const engineUpstreamUrl = 'https://github.com/arxdeus/xcross';

/// Tests point this at a folder laid out like an installed copy.
@visibleForTesting
Directory? debugLicencesDirectory;

/// What the installed copy ships: `NOTICE.txt` and the engine's `LICENSE`.
class ShippedNotices {
  const ShippedNotices({this.notice, this.engineLicence});

  /// `NOTICE.txt` next to the app, when present.
  final String? notice;

  /// `xcross/LICENSE` (the AGPL-3.0 text), when present.
  final String? engineLicence;

  static ShippedNotices read(Directory appDirectory) {
    String? text(String relative) {
      final file = File(p.join(appDirectory.path, relative));
      try {
        return file.existsSync() ? file.readAsStringSync() : null;
      } on FileSystemException {
        return null;
      }
    }

    return ShippedNotices(
      notice: text('NOTICE.txt'),
      engineLicence: text(p.join('xcross', 'LICENSE')),
    );
  }
}

Future<void> showLicencesDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) =>
      Services(services: Services.of(context), child: const _LicencesDialog()),
);

class _LicencesDialog extends StatelessWidget {
  const _LicencesDialog();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final appDirectory =
        debugLicencesDirectory ?? File(Platform.resolvedExecutable).parent;
    final shipped = ShippedNotices.read(appDirectory);
    return AlertDialog(
      title: const Text('Licences and notices'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 520),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(
                alignment: AlignmentDirectional.centerStart,
                child: XBrand(showName: true),
              ),
              const SizedBox(height: XSpace.s3),
              const XNote(
                '$productName is a commercial product with a free plan and '
                'paid Pro passes. Your licence terms are those you accept '
                'when you start a trial or buy a pass.',
              ),
              const SizedBox(height: XSpace.s3),
              Text('The xcross engine (open source)', style: XType.section),
              const SizedBox(height: XSpace.s1),
              const XNote(
                'The command-line engine bundled with this app is xcross, '
                'free software under the GNU AGPL-3.0. It runs as a separate '
                'program that $productName starts. Its corresponding source, '
                'including our changes, is public.',
              ),
              const SizedBox(height: XSpace.s2),
              Wrap(
                spacing: XSpace.s2,
                children: [
                  XButton(
                    label: 'Open the engine source',
                    variant: XButtonVariant.secondary,
                    icon: Icons.code,
                    onPressed: () => services.launcher.openUrl(engineSourceUrl),
                  ),
                  XButton(
                    label: 'Upstream project',
                    variant: XButtonVariant.text,
                    onPressed: () =>
                        services.launcher.openUrl(engineUpstreamUrl),
                  ),
                ],
              ),
              const SizedBox(height: XSpace.s3),
              Text('GNU AGPL-3.0 (the xcross engine)', style: XType.section),
              const SizedBox(height: XSpace.s1),
              _TextBox(
                key: const ValueKey('licences-agpl'),
                text:
                    shipped.engineLicence ??
                    'The licence text was not found next to this copy of the '
                        'app (xcross/LICENSE). Read it with the engine source.',
                colour: c.textSecondary,
              ),
              const SizedBox(height: XSpace.s3),
              Text('Notices', style: XType.section),
              const SizedBox(height: XSpace.s1),
              _TextBox(
                key: const ValueKey('licences-notice'),
                text:
                    shipped.notice ??
                    'NOTICE.txt was not found next to this copy of the app. '
                        '$productName is not affiliated with or endorsed by '
                        'Apple Inc. No Apple software is included.',
                colour: c.textSecondary,
              ),
            ],
          ),
        ),
      ),
      actions: [
        XButton(
          label: 'Close',
          variant: XButtonVariant.text,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _TextBox extends StatelessWidget {
  const _TextBox({super.key, required this.text, required this.colour});

  final String text;
  final Color colour;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(maxHeight: 180),
    padding: const EdgeInsets.all(XSpace.s2),
    decoration: BoxDecoration(
      border: Border.all(color: colour.withValues(alpha: 0.3)),
      borderRadius: BorderRadius.circular(6),
    ),
    child: SingleChildScrollView(
      child: SelectableText(text, style: XType.mono.copyWith(color: colour)),
    ),
  );
}
