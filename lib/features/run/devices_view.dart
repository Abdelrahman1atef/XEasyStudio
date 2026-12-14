import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../adapters/hosted_pages.dart';
import '../workbench/ide_widgets.dart';
import '../workbench/project_session.dart';

/// The Devices tool window (spec 044 §3.8): the iPhones xcross sees, the
/// one Run uses, and the device pages.
class DevicesView extends StatelessWidget {
  const DevicesView({super.key, required this.session});

  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final devices = services.devices;
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([devices, services.settings]),
      builder: (context, _) {
        final list = devices.devices ?? const [];
        final selected = devices.selected;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PanelHeader(
              title: 'Devices',
              actions: [
                IdeIconButton(
                  icon: Icons.refresh,
                  tooltip: 'Refresh',
                  onPressed: devices.refresh,
                ),
              ],
            ),
            if (devices.refreshing)
              LinearProgressIndicator(minHeight: 2, color: c.primary),
            if (devices.serviceDown)
              Padding(
                padding: const EdgeInsets.all(XSpace.s3),
                child: Text(
                  'The device service is not reachable. Check the Apple Mobile Device service, then refresh.',
                  style: XType.support.copyWith(color: c.warning),
                ),
              ),
            Expanded(
              child: list.isEmpty
                  ? const PanelHint(
                      'Plug in an iPhone with a USB cable and trust this computer.',
                      icon: Icons.phone_iphone,
                    )
                  : ListView(
                      children: [
                        for (final d in list)
                          IdeRow(
                            height: 48,
                            selected: selected?.udid == d.udid,
                            onTap: () => devices.select(d.udid),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.phone_iphone,
                                  size: 20,
                                  color: selected?.udid == d.udid
                                      ? c.onSelection
                                      : c.success,
                                ),
                                const SizedBox(width: XSpace.s2),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        d.name,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        'iOS ${d.osVersion ?? '?'} · ${d.connection}',
                                        style: XType.statusMeta.copyWith(
                                          color: c.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (selected?.udid == d.udid)
                                  Text(
                                    'Run target',
                                    style: XType.statusMeta.copyWith(
                                      color: c.onSelection,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(XSpace.s2),
              child: Wrap(
                spacing: XSpace.s2,
                runSpacing: XSpace.s1,
                children: [
                  OutlinedButton(
                    onPressed: () =>
                        session.editors.openView(StudioPage.buildRun.tab),
                    child: const Text('Build & Run page'),
                  ),
                  OutlinedButton(
                    onPressed: () =>
                        session.editors.openView(StudioPage.logs.tab),
                    child: const Text('Logs & Debug page'),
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
