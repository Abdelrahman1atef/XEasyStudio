// Spec 034 edge case: two Studio windows share one stored key and one licence.json.
// Each window reloads before a check or an activation, and a computer is never
// registered under two machine IDs.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';

import '../support/fake_licence_provider.dart';

const _key = 'PRO-CCCC-DDDD-5678';

final _config = LicenceConfig.parse(
  url: 'https://licence.example',
  buildDate: '2026-11-01',
);

class _Windows {
  _Windows(Directory dir) {
    cache = File('${dir.path}/licence.json');
    provider = FakeLicenceProvider(
      keys: {
        _key: LicenceResult(
          status: LicenceStatus.activeNotRenewing,
          plan: 'pro',
          endsAt: DateTime.utc(2099),
          paidMonths: 12,
        ),
      },
    );
    store = MemoryKeyStore(); // the OS key store: one per computer
  }

  late final File cache;
  late final FakeLicenceProvider provider;
  late final MemoryKeyStore store;

  /// A window with its own random ID source, to prove the file's ID wins.
  LicenceController window(String idIfAsked) => LicenceController(
    config: _config,
    keyStore: store,
    provider: provider,
    cacheFile: cache,
    newMachineId: () => idIfAsked,
  );

  Set<String> get machineIds => {
    for (final call in provider.calls) call.fields['machineId']!,
  };

  int count(String op) => provider.calls.where((c) => c.op == op).length;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('studio-two-windows-'));
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'both windows start empty: the first request fixes one machine ID for both',
    () async {
      final rig = _Windows(dir);
      final a = rig.window('machine-A');
      final b = rig.window('machine-B');
      await a.load();
      await b.load(); // both saw "no ID yet"
      await b.activate(_key); // B asks first and writes its ID
      await a.checkNow(); // A must adopt B's ID, not mint its own
      expect(rig.machineIds, {
        'machine-B',
      }, reason: 'one computer, one machine ID');
      expect(a.effective.state, LicenceState.pro);
    },
  );

  test(
    "a stale window sends the other window's key and ID, and shows Pro",
    () async {
      final rig = _Windows(dir);
      final a = rig.window('machine-A');
      final b = rig.window('machine-B');
      await a.load();
      await b.load(); // B loaded before A activated: no key, Free
      expect(b.effective.state, LicenceState.free);
      await a.activate(_key);
      await b.checkNow();
      expect(
        b.effective.state,
        LicenceState.pro,
        reason: 'B reloaded the key and the cache',
      );
      expect(rig.machineIds, {'machine-A'});
      expect(rig.count('activate'), 1);
      expect(rig.count('validate'), 1);
    },
  );

  test('entering the same key in the second window does not register the machine twice', () async {
    final rig = _Windows(dir);
    final a = rig.window('machine-A');
    final b = rig.window('machine-B');
    await a.load();
    await b.load();
    await a.activate(_key);
    await b.activate(_key); // the same key, same computer
    expect(rig.count('activate'), 1, reason: 'only the first window activates');
    expect(rig.machineIds, {'machine-A'});
    expect(b.effective.state, LicenceState.pro);
  });

  test('a key removed in one window is not checked by the other', () async {
    final rig = _Windows(dir);
    final a = rig.window('machine-A');
    final b = rig.window('machine-B');
    await a.load();
    await a.activate(_key);
    await b.load();
    expect(b.effective.state, LicenceState.pro);
    await a.deactivate();
    final validatesBefore = rig.count('validate');
    await b.checkNow();
    expect(
      rig.count('validate'),
      validatesBefore,
      reason: 'B has no key to send any more',
    );
    expect(b.effective.state, LicenceState.free);
  });

  test('one window alone behaves as before (the ID is written before the first request)', () async {
    final rig = _Windows(dir);
    final a = rig.window('machine-A');
    await a.load();
    await a.activate(_key);
    expect(rig.cache.readAsStringSync(), contains('machine-A'));
    expect(
      rig.cache.readAsStringSync(),
      isNot(contains(_key)),
      reason: 'the key is never in licence.json',
    );
  });
}
