import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/cli/secret_redactor.dart';
import 'package:xeasy_studio/src/licence/entitlements.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';

import '../support/fake_licence_provider.dart';

final _start = DateTime.utc(2026, 11, 9, 12);
final _config = LicenceConfig.parse(
  url: 'https://licence.example',
  buildDate: '2026-11-01',
);

const _trialKey = 'TRIAL-AAAA-BBBB-1234';
const _proKey = 'PRO-CCCC-DDDD-5678';
const _otherProKey = 'PRO-EEEE-FFFF-9012';

/// A key store that refuses to keep anything (no protected storage).
class _BrokenStore extends MemoryKeyStore {
  @override
  bool get persistent => true;

  @override
  Future<bool> write(String key) async => false;
}

class _Rig {
  _Rig({
    LicenceConfig? config,
    LicenceKeyStore? store,
    File? cacheFile,
    Map<String, LicenceResult>? keys,
  }) : provider = FakeLicenceProvider(
         keys:
             keys ??
             {
               _trialKey: LicenceResult(
                 status: LicenceStatus.trialing,
                 plan: 'trial',
                 endsAt: _start.add(const Duration(days: 14)),
                 paidMonths: 0,
               ),
               _proKey: LicenceResult(
                 status: LicenceStatus.activeNotRenewing,
                 plan: 'pro',
                 endsAt: DateTime.utc(2027, 11, 9),
                 paidMonths: 12,
               ),
               _otherProKey: LicenceResult(
                 status: LicenceStatus.activeNotRenewing,
                 plan: 'pro',
                 endsAt: DateTime.utc(2026, 12, 9),
                 paidMonths: 1,
               ),
             },
       ),
       store = store ?? MemoryKeyStore() {
    controller = LicenceController(
      config: config ?? _config,
      keyStore: this.store,
      provider: provider,
      cacheFile: cacheFile,
      clock: () => now,
      monotonic: () => elapsed,
      newMachineId: () => 'machine-${++_ids}',
    );
  }

  final FakeLicenceProvider provider;
  final LicenceKeyStore store;
  late final LicenceController controller;
  DateTime now = _start;
  Duration elapsed = Duration.zero;
  int _ids = 0;

  /// Advances both the wall clock and monotonic time.
  void pass(Duration d) {
    now = now.add(d);
    elapsed += d;
  }

  EffectiveLicence get state => controller.effective;
}

void main() {
  group('Free with no key (US1)', () {
    test('AC-034-1 no key: Free, and no licence request at all', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.free);
      expect(rig.state.tier, Tier.free);
      expect(rig.provider.calls, isEmpty);
    });

    test('AC-034-2 entitlement table: Free locks every Pro feature', () {
      for (final feature in ProFeature.values) {
        expect(Entitlements.allows(Tier.free, feature), isFalse);
        for (final tier in [Tier.trial, Tier.pro, Tier.team]) {
          expect(Entitlements.allows(tier, feature), isTrue);
        }
      }
    });

    test('AC-034-34 account limits: Free 1, Pro 2, Trial and Team none', () {
      expect(Entitlements.accountLimit(Tier.free), 1);
      expect(Entitlements.accountLimit(Tier.pro), 2);
      expect(Entitlements.accountLimit(Tier.trial), isNull);
      expect(Entitlements.accountLimit(Tier.team), isNull);
    });
  });

  group('Activation (US2)', () {
    test(
      'AC-034-7 AC-034-8 a trial key unlocks everything and is stored',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_trialKey);
        expect(rig.state.state, LicenceState.trial);
        expect(rig.state.tier, Tier.trial);
        expect(rig.state.endsAt, _start.add(const Duration(days: 14)));
        expect(rig.controller.accountLimit, isNull);
        expect(await rig.store.read(), _trialKey);
        expect(rig.controller.message?.error, isFalse);
      },
    );

    test('AC-034-9 a paid pass is Pro and shows when it ends', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(rig.state.state, LicenceState.pro);
      expect(rig.state.endsAt, DateTime.utc(2027, 11, 9));
      expect(rig.controller.message!.text, contains('2027-11-09'));
    });

    test(
      'AC-034-10 a refused key stores nothing and keeps the old state',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_proKey);
        await rig.controller.activate('WRONG-KEY');
        expect(rig.state.state, LicenceState.pro);
        expect(await rig.store.read(), _proKey);
        expect(rig.controller.message!.error, isTrue);
        expect(rig.controller.message!.text, contains('not valid'));
      },
    );

    test('AC-034-11 machine limit: nothing stored, a way out', () async {
      final rig = _Rig(
        keys: {
          _proKey: const LicenceResult(
            status: LicenceStatus.limitReached,
            activationsAllowed: 2,
          ),
        },
      );
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(rig.state.state, LicenceState.free);
      expect(await rig.store.read(), isNull);
      expect(rig.controller.message!.text, contains('2 machines'));
      expect(rig.controller.message!.text, contains('Deactivate this machine'));
    });

    test('AC-034-12 unreachable: nothing stored, try again', () async {
      final rig = _Rig()..provider.reachable = false;
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(rig.state.state, LicenceState.free);
      expect(await rig.store.read(), isNull);
      expect(rig.controller.message!.text, contains('could not be reached'));
    });

    test('AC-034-13 spaces are trimmed and the key is masked', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate('  \n$_proKey \r\n');
      expect(await rig.store.read(), _proKey);
      expect(rig.controller.maskedKey, '•••• 5678');
      expect(rig.provider.calls.single.fields['key'], _proKey);
    });

    test('AC-034-14 an unknown plan unlocks only Free', () async {
      final rig = _Rig(
        keys: {
          _proKey: LicenceResult(
            status: LicenceStatus.activeNotRenewing,
            plan: 'enterprise',
            endsAt: DateTime.utc(2027),
          ),
        },
      );
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(rig.state.tier, Tier.free);
      expect(rig.state.reason, LicenceReason.unknownProduct);
    });
  });

  group('Checks and the offline window (US3, spec 041)', () {
    test('AC-034-15 AC-034-16 a check records its time and answer', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.pass(const Duration(hours: 24));
      await rig.controller.checkNow();
      expect(rig.controller.lastSuccessAt, rig.now);
      expect(rig.provider.calls.last.op, 'validate');
    });

    test('AC-034-17 offline within 30 minutes keeps the tier', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.provider.reachable = false;
      rig.pass(const Duration(minutes: 10));
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.offline);
      expect(rig.state.tier, Tier.pro);
      expect(rig.state.windowLeft, const Duration(minutes: 20));
    });

    test(
      'AC-034-18 AC-034-19 after 30 minutes offline: locked, then restored',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_proKey);
        rig.provider.reachable = false;
        rig.pass(const Duration(minutes: 40));
        await rig.controller.checkNow();
        expect(rig.state.state, LicenceState.offlineLocked);
        expect(rig.state.reason, LicenceReason.offlineTooLong);
        // 12 paid months and an older build: the fallback keeps Pro.
        expect(rig.state.viaFallback, isTrue);
        rig.provider.reachable = true;
        await rig.controller.checkNow();
        expect(rig.state.state, LicenceState.pro);
        expect(rig.state.viaFallback, isFalse);
      },
    );

    test('AC-041-3 without the fallback, a locked window means Free', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_otherProKey);
      rig.provider.reachable = false;
      rig.pass(const Duration(minutes: 40));
      expect(rig.state.state, LicenceState.offlineLocked);
      expect(rig.state.tier, Tier.free);
    });

    test('AC-034-20 a revoked key lapses at once', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.provider.keys[_proKey] = const LicenceResult(
        status: LicenceStatus.revoked,
      );
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.lapsed);
      expect(rig.state.tier, Tier.free);
      expect(rig.state.reason, LicenceReason.revoked);
      expect(rig.controller.notice, isNotNull);
    });

    test('AC-034-21 the trial ended: Lapsed, says the trial ended', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_trialKey);
      rig.provider.keys[_trialKey] = LicenceResult(
        status: LicenceStatus.expired,
        plan: 'trial',
        endsAt: _start.add(const Duration(days: 14)),
      );
      rig.pass(const Duration(days: 15));
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.lapsed);
      expect(rig.state.reason, LicenceReason.trialEnded);
    });

    test('AC-034-22 a pass ends on its date even with no network', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_otherProKey);
      rig.provider.reachable = false;
      rig.now = DateTime.utc(2026, 12, 9, 0, 1);
      rig.elapsed += rig.now.difference(_start);
      // Before the window runs out, the end date already lapses the pass.
      expect(rig.state.state, LicenceState.lapsed);
      expect(rig.state.reason, LicenceReason.expired);
    });

    test('AC-034-24 moving the clock back gains no offline time', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_otherProKey);
      rig.provider.reachable = false;
      rig.pass(const Duration(minutes: 20));
      await rig.controller.checkNow();
      // The clock goes back 5 days while 20 more real minutes pass.
      rig.now = rig.now.subtract(const Duration(days: 5));
      rig.elapsed += const Duration(minutes: 20);
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.offlineLocked);
    });

    test(
      'AC-034-25 clock forward past the window: Free; a check then decides',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_otherProKey);
        rig.provider.reachable = false;
        rig.now = rig.now.add(const Duration(days: 10));
        await rig.controller.checkNow();
        expect(rig.state.tier, Tier.free);
        rig.now = rig.now.subtract(const Duration(days: 10));
        rig.provider.reachable = true;
        await rig.controller.checkNow();
        expect(rig.state.state, LicenceState.pro);
      },
    );
  });

  group('Deactivate and switch (US5)', () {
    test('AC-034-30 deactivate frees the slot and forgets the key', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(await rig.controller.deactivate(), isTrue);
      expect(rig.provider.calls.last.op, 'deactivate');
      expect(rig.state.state, LicenceState.free);
      expect(await rig.store.read(), isNull);
      expect(rig.controller.maskedKey, isNull);
    });

    test(
      'AC-034-31 a failed release keeps the key; "anyway" removes it',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_proKey);
        rig.provider.deactivateReachable = false;
        expect(await rig.controller.deactivate(), isFalse);
        expect(await rig.store.read(), _proKey);
        expect(rig.controller.message!.text, contains('still uses'));
        expect(await rig.controller.deactivate(force: true), isTrue);
        expect(await rig.store.read(), isNull);
        expect(rig.controller.message!.text, contains('slot stays taken'));
      },
    );

    test(
      'AC-034-33 a new key is activated first, then the old one released',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        await rig.controller.activate(_trialKey);
        await rig.controller.activate(_proKey);
        expect(rig.provider.calls.map((c) => c.op), [
          'activate',
          'activate',
          'deactivate',
        ]);
        expect(rig.provider.calls.last.fields['key'], _trialKey);
        expect(rig.state.state, LicenceState.pro);
        expect(await rig.store.read(), _proKey);
      },
    );
  });

  group('Perpetual fallback (US7)', () {
    test('AC-034-37 12 paid months keep Pro in older builds', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.provider.keys[_proKey] = LicenceResult(
        status: LicenceStatus.expired,
        plan: 'pro',
        endsAt: DateTime.utc(2027, 11, 9),
        paidMonths: 12,
      );
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.lapsed);
      expect(rig.state.tier, Tier.pro);
      expect(rig.state.viaFallback, isTrue);
      expect(rig.controller.accountLimit, 2);
      expect(rig.state.fallbackThrough, DateTime.utc(2027, 11, 9));
    });

    test(
      'AC-034-38 a build made after the paid-through date is Free',
      () async {
        final rig = _Rig(
          config: LicenceConfig.parse(
            url: 'https://licence.example',
            buildDate: '2028-01-01',
          ),
        );
        await rig.controller.load();
        await rig.controller.activate(_proKey);
        rig.provider.keys[_proKey] = LicenceResult(
          status: LicenceStatus.expired,
          plan: 'pro',
          endsAt: DateTime.utc(2027, 11, 9),
          paidMonths: 12,
        );
        await rig.controller.checkNow();
        expect(rig.state.tier, Tier.free);
        expect(rig.state.fallbackThrough, DateTime.utc(2027, 11, 9));
      },
    );

    test('AC-034-39 fewer than 12 paid months: no fallback', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_otherProKey);
      rig.provider.keys[_otherProKey] = LicenceResult(
        status: LicenceStatus.expired,
        plan: 'pro',
        endsAt: DateTime.utc(2026, 12, 9),
        paidMonths: 1,
      );
      await rig.controller.checkNow();
      expect(rig.state.tier, Tier.free);
    });

    test('AC-034-40 revoked: no fallback even after 12 months', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.provider.keys[_proKey] = const LicenceResult(
        status: LicenceStatus.revoked,
      );
      await rig.controller.checkNow();
      expect(rig.state.tier, Tier.free);
    });

    test('AC-034-41 the fallback holds offline for any length', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      rig.provider.reachable = false;
      rig.pass(const Duration(days: 900));
      expect(rig.state.tier, Tier.pro);
      expect(rig.state.viaFallback, isTrue);
    });
  });

  group('Licence traffic and the key (US8)', () {
    test('AC-034-42 every request holds only allow-listed fields', () async {
      final sent = <Map<String, String>>[];
      final provider = LocalLicenceProvider(
        Uri.parse('https://licence.example'),
        http: (url, fields) async {
          sent.add(fields);
          return (status: 200, body: {'ok': true, 'status': 'invalid'});
        },
      );
      await provider.activate(key: 'K', machineId: 'M');
      await provider.validate(key: 'K', machineId: 'M');
      await provider.deactivate(key: 'K', machineId: 'M');
      await provider.startTrial(email: 'a@b.co', machineId: 'M');
      expect(sent, hasLength(4));
      for (final fields in sent) {
        expect(licenceRequestFields.containsAll(fields.keys), isTrue);
      }
    });

    test('AC-034-43 routes go only to the configured host', () async {
      final urls = <Uri>[];
      final provider = LocalLicenceProvider(
        Uri.parse('https://licence.example/base/'),
        http: (url, fields) async {
          urls.add(url);
          return (status: 200, body: {'status': 'invalid'});
        },
      );
      await provider.validate(key: 'K', machineId: 'M');
      await provider.deactivate(key: 'K', machineId: 'M');
      expect(urls.map((u) => u.toString()), [
        'https://licence.example/base/api/licence/validate',
        'https://licence.example/base/api/licence/deactivate',
      ]);
    });

    test('AC-034-44 the key never reaches licence.json', () async {
      final dir = await Directory.systemTemp.createTemp('licence_test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/licence.json');
      final rig = _Rig(cacheFile: file);
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      await rig.controller.checkNow();
      final text = await file.readAsString();
      expect(text, isNot(contains(_proKey)));
      expect(jsonDecode(text)['keyLast4'], '5678');
      // A restart reads the state back from the cache and the store.
      final again = LicenceController(
        config: _config,
        keyStore: rig.store,
        provider: rig.provider,
        cacheFile: file,
        clock: () => rig.now,
      );
      await again.load();
      expect(again.effective.state, LicenceState.pro);
    });

    test('AC-034-45 the active key is redacted from job output', () async {
      final rig = _Rig();
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      final redactor = SecretRedactor.forCommand(['xcross', 'doctor']);
      expect(redactor.redact('echo $_proKey'), 'echo [redacted]');
      await rig.controller.deactivate();
      expect(
        SecretRedactor.forCommand(const []).redact(_proKey),
        _proKey,
        reason: 'a released key is no longer a secret of this session',
      );
    });

    test(
      'AC-034-46 no protected storage: kept for this session only',
      () async {
        final dir = await Directory.systemTemp.createTemp('licence_test');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/licence.json');
        final rig = _Rig(store: _BrokenStore(), cacheFile: file);
        await rig.controller.load();
        await rig.controller.activate(_proKey);
        expect(rig.state.state, LicenceState.pro);
        expect(rig.controller.sessionOnly, isTrue);
        expect(await file.readAsString(), isNot(contains(_proKey)));
        // After a restart the key is gone, and the card can say why.
        final again = LicenceController(
          config: _config,
          keyStore: _BrokenStore(),
          provider: rig.provider,
          cacheFile: file,
          clock: () => rig.now,
        );
        await again.load();
        expect(again.effective.state, LicenceState.free);
        expect(again.keyLost, isTrue);
      },
    );

    test(
      'AC-034-47 the machine ID is a hash of the host ID, never the host',
      () async {
        final provider = FakeLicenceProvider();
        final controller = LicenceController(
          config: _config,
          keyStore: MemoryKeyStore(),
          provider: provider,
        );
        await controller.startTrial('dev@example.com');
        final id = provider.calls.single.fields['machineId']!;
        // 64 hex when the OS ID can be read, else a random 32-hex fallback.
        expect(id, matches(RegExp(r'^([0-9a-f]{64}|[0-9a-f]{32})$')));
        expect(id, isNot(contains(Platform.localHostname.toLowerCase())));
      },
    );
  });

  group('Provider by configuration (US9)', () {
    test('AC-034-50 the build sets the provider; URLs must be safe', () {
      expect(_config.configured, isTrue);
      expect(_config.providerId, 'local');
      expect(
        LicenceConfig.parse(url: 'http://licence.example').configured,
        isFalse,
      );
      expect(
        LicenceConfig.parse(url: 'http://localhost:8090').configured,
        isTrue,
      );
      expect(LicenceConfig.parse().configured, isFalse);
      expect(
        LicenceConfig.parse(url: 'https://x.example', off: true).off,
        isTrue,
      );
    });

    test('AC-034-51 a key from another store is never sent', () async {
      final store = MemoryKeyStore(_proKey);
      final cache = LicenceCache(
        providerId: 'polar',
        keyLast4: '5678',
        last: LicenceResult(
          status: LicenceStatus.active,
          plan: 'pro',
          endsAt: DateTime.utc(2027),
        ),
        lastSuccessAt: _start,
      );
      final dir = await Directory.systemTemp.createTemp('licence_test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/licence.json')
        ..writeAsStringSync(jsonEncode(cache.toJson()));
      final rig = _Rig(store: store, cacheFile: file);
      await rig.controller.load();
      await rig.controller.checkNow();
      expect(rig.provider.calls, isEmpty);
      expect(rig.state.reason, LicenceReason.otherStore);
      expect(rig.state.tier, Tier.free);
    });

    test('A developer build unlocks everything and sends nothing', () async {
      final rig = _Rig(config: LicenceConfig.parse(off: true));
      await rig.controller.load();
      await rig.controller.checkNow();
      expect(rig.state.state, LicenceState.developer);
      for (final f in ProFeature.values) {
        expect(rig.controller.allows(f), isTrue);
      }
      expect(rig.provider.calls, isEmpty);
    });

    test('A build with no licence service is Free and says why', () async {
      final rig = _Rig(config: LicenceConfig.parse());
      await rig.controller.load();
      await rig.controller.activate(_proKey);
      expect(rig.state.tier, Tier.free);
      expect(rig.controller.message!.text, contains('no licence service'));
      expect(rig.provider.calls, isEmpty);
    });
  });

  group('Local provider (Phase 1)', () {
    test('AC-034L-1 the trial asks by email; the key comes by email', () async {
      final rig = _Rig();
      await rig.controller.load();
      expect(await rig.controller.startTrial('not-an-email'), isFalse);
      expect(rig.provider.calls, isEmpty);
      expect(await rig.controller.startTrial(' dev@example.com '), isTrue);
      expect(rig.provider.calls.single.op, 'trial');
      expect(rig.provider.calls.single.fields['email'], 'dev@example.com');
      expect(rig.controller.message!.text, contains('dev@example.com'));
      rig.provider.trialReply = const TrialReply(
        started: false,
        reason: 'trial already used',
      );
      expect(await rig.controller.startTrial('dev@example.com'), isFalse);
      expect(rig.controller.message!.text, contains('already used'));
      // The same machine ID is used for every call of this install.
      expect(
        rig.provider.calls.map((c) => c.fields['machineId']).toSet(),
        hasLength(1),
      );
    });

    test('AC-034L-2 the service answers map to licence results', () {
      LicenceResult? map(Map<String, Object?> body) =>
          LocalLicenceProvider.parseValidate(body);
      final ends = DateTime.utc(2027, 1, 1).millisecondsSinceEpoch;
      expect(
        map({'status': 'trial', 'plan': 'trial', 'expiresAt': ends})!.status,
        LicenceStatus.trialing,
      );
      final pro = map({
        'status': 'active',
        'plan': 'pro',
        'expiresAt': ends,
        'paidMonths': 12,
      })!;
      expect(pro.status, LicenceStatus.activeNotRenewing);
      expect(pro.endsAt, DateTime.utc(2027, 1, 1));
      expect(pro.paidMonths, 12);
      expect(map({'status': 'expired'})!.status, LicenceStatus.expired);
      expect(map({'status': 'revoked'})!.status, LicenceStatus.revoked);
      expect(map({'status': 'invalid'})!.status, LicenceStatus.invalid);
      final limit = map({'status': 'too_many_machines', 'max': 2})!;
      expect(limit.status, LicenceStatus.limitReached);
      expect(limit.activationsAllowed, 2);
      // Unknown or incomplete answers are not understood.
      expect(map({'status': 'maybe'}), isNull);
      expect(map({'status': 'active', 'plan': 'pro'}), isNull);
    });

    test(
      'AC-034L-2 errors and odd shapes are unreachable, not lapses',
      () async {
        for (final reply in [
          (status: 500, body: {'status': 'revoked'} as Object?),
          (status: 200, body: 'oops' as Object?),
          (status: 200, body: {'status': 'gone'} as Object?),
        ]) {
          final provider = LocalLicenceProvider(
            Uri.parse('https://licence.example'),
            http: (url, fields) async => reply,
          );
          expect(
            await provider.validate(key: 'K', machineId: 'M'),
            isA<Unreachable<LicenceResult>>(),
          );
        }
        final failing = LocalLicenceProvider(
          Uri.parse('https://licence.example'),
          http: (url, fields) => throw const SocketException('down'),
        );
        expect(
          await failing.validate(key: 'K', machineId: 'M'),
          isA<Unreachable<LicenceResult>>(),
        );
      },
    );

    test(
      'AC-034L-3 DPAPI: the key goes through stdin, never arguments',
      () async {
        final dir = await Directory.systemTemp.createTemp('licence_test');
        addTearDown(() => dir.delete(recursive: true));
        final runs = <({List<String> args, String? stdin})>[];
        final store = WindowsDpapiKeyStore(
          File('${dir.path}/licence.key'),
          run: (exe, args, {stdin}) async {
            runs.add((args: args, stdin: stdin));
            final protect = args.last.contains('::Protect(');
            return (exitCode: 0, stdout: protect ? 'U0VBTEVE' : _proKey);
          },
        );
        expect(await store.write(_proKey), isTrue);
        expect(
          await File('${dir.path}/licence.key').readAsString(),
          'U0VBTEVE',
        );
        expect(await store.read(), _proKey);
        for (final run in runs) {
          expect(run.args.join(' '), isNot(contains(_proKey)));
        }
        expect(runs.first.stdin, _proKey);
        expect(runs.last.stdin, 'U0VBTEVE');
      },
    );

    test(
      'AC-034L-3 DPAPI round trip on this Windows machine',
      () async {
        final dir = await Directory.systemTemp.createTemp('licence_test');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/licence.key');
        final store = WindowsDpapiKeyStore(file);
        expect(await store.write(_proKey), isTrue);
        expect(await file.readAsString(), isNot(contains(_proKey)));
        expect(await store.read(), _proKey);
        await store.delete();
        expect(await store.read(), isNull);
      },
      skip: Platform.isWindows ? false : 'Windows only',
      timeout: const Timeout(Duration(minutes: 1)),
    );

    test('AC-034L-4 secret-tool gets the key on stdin', () async {
      final runs = <({List<String> args, String? stdin})>[];
      final store = SecretToolKeyStore(
        service: 'studio-licence',
        run: (exe, args, {stdin}) async {
          runs.add((args: args, stdin: stdin));
          return (
            exitCode: 0,
            stdout: args.first == 'lookup' ? '$_proKey\n' : '',
          );
        },
      );
      expect(await store.write(_proKey), isTrue);
      expect(await store.read(), _proKey);
      await store.delete();
      expect(runs.map((r) => r.args.first), ['store', 'lookup', 'clear']);
      expect(runs.first.stdin, _proKey);
      for (final run in runs) {
        expect(run.args, isNot(contains(_proKey)));
      }
    });
  });

  group('Build date parsing', () {
    test(
      'a date-only BUILD_DATE is that day in UTC, whatever the time zone',
      () {
        final c = LicenceConfig.parse(buildDate: '2026-11-09');
        expect(c.buildDate, DateTime.utc(2026, 11, 9));
        expect(
          LicenceConfig.parse(buildDate: ' 2026-12-01 ').buildDate,
          DateTime.utc(2026, 12, 1),
        );
      },
    );

    test('a full timestamp keeps its instant; junk or empty means no fallback date', () {
      expect(
        LicenceConfig.parse(buildDate: '2026-11-09T10:00:00Z').buildDate,
        DateTime.utc(2026, 11, 9, 10),
      );
      expect(LicenceConfig.parse(buildDate: 'garbage').buildDate, isNull);
      expect(LicenceConfig.parse().buildDate, isNull);
    });
  });
}
