//   node docs/business/licence-service/dev/pb_e2e.js --pb <pocketbase> \
//        --hold 240 --out key.json
//   LICENCE_E2E_URL=<url> LICENCE_E2E_KEY=<key> flutter test \
//        test/licence/pocketbase_e2e_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';

void main() {
  final url = Platform.environment['LICENCE_E2E_URL'] ?? '';
  final key = Platform.environment['LICENCE_E2E_KEY'] ?? '';
  final skip = url.isEmpty || key.isEmpty
      ? 'set LICENCE_E2E_URL and LICENCE_E2E_KEY (see the header)'
      : null;

  test(
    'AC-034E-13 a key from the real server activates, checks and releases',
    () async {
      final config = LicenceConfig.parse(url: url);
      expect(config.configured, isTrue, reason: 'http to 127.0.0.1 is allowed');
      final studio = LicenceController(
        config: config,
        keyStore: MemoryKeyStore(),
        provider: LocalLicenceProvider(config.serviceUrl!),
      );
      await studio.load();
      await studio.activate(key);
      expect(
        studio.effective.state,
        LicenceState.trial,
        reason: '${studio.message?.text}',
      );
      expect(studio.maskedKey, 'â€¢â€¢â€¢â€¢ ${key.substring(key.length - 4)}');
      await studio.checkNow();
      expect(studio.effective.state, LicenceState.trial);
      expect(await studio.deactivate(), isTrue);
      expect(studio.effective.state, LicenceState.free);
      // A wrong key is refused by the real server and stores nothing.
      await studio.activate('AAAA-BBBB-CCCC-DDDD-EEEE-FFFF');
      expect(studio.hasKey, isFalse);
      expect(studio.message!.text, contains('not valid'));
    },
    skip: skip,
  );
}
