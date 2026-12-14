import 'package:flutter/material.dart';

import '../../design_system/design_system.dart';
import '../../src/cli/xcross_events.dart';
// development-signed apps. xcross does not report whether it is on (nothing in
// `devices --json`, and no amfi/developer-mode command), so the state is
// UNKNOWN and the hint is shown, not hidden. Apple says the switch only appears
// in Settings after pairing has started or if the phone was ever paired to a
// Mac, hence the second sentence. DEVICE CHECK NEEDED: confirm on a real
// iPhone, from Windows, that the switch appears after Trust and one install.

/// The hint's two sentences, in English (the Arabic text is added by the
/// marketing lane, in docs/business/copy/studio-licence-ar.md).
const developerModeHint =
    'On iOS 16 or later, turn on Developer Mode: Settings â†’ Privacy & '
    'Security â†’ Developer Mode, then restart the iPhone.';

const developerModeMissingSwitch =
    "If you don't see the switch, connect the iPhone to this PC, unlock it "
    'and tap Trust, then try installing an app once; the switch appears '
    'after that.';

/// Whether to show the hint for [devices]: always while the state is unknown,
/// except when every connected iPhone is older than iOS 16.
bool needsDeveloperModeHint(List<ConnectedDevice>? devices) {
  if (devices == null || devices.isEmpty) return true;
  return devices.any((device) {
    final major = int.tryParse((device.osVersion ?? '').split('.').first);
    return major == null || major >= 16;
  });
}

class DeveloperModeHint extends StatelessWidget {
  const DeveloperModeHint({super.key, required this.devices});

  final List<ConnectedDevice>? devices;

  @override
  Widget build(BuildContext context) {
    if (!needsDeveloperModeHint(devices)) return const SizedBox.shrink();
    return const XCallout(
      key: ValueKey('developer-mode-hint'),
      status: XStatus.warning,
      title: 'Developer Mode',
      children: [XNote(developerModeHint), XNote(developerModeMissingSwitch)],
    );
  }
}
