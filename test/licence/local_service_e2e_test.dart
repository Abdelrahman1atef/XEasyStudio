// served by the dev server (docs/business/licence-service/dev). It covers the
// trial, a purchase that replaces the trial key, the machine limit,
// deactivation and a refund. PocketBase and Paymob test mode are E08.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';
import 'package:xeasy_studio/src/licence/licence_state.dart';

final _server = File('../../docs/business/licence-service/dev/dev_server.js')
    .absolute;

bool get _hasNode {
  try {
    return Process.runSync('node', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

final _keyPattern = RegExp(r'[0-9A-Z]{4}(?:-[0-9A-Z]{4}){5}');

void main() {
  final skip = !_server.existsSync()
      ? 'the dev server is not in this checkout'
      : !_hasNode
      ? 'Node.js is not installed'
      : null;

  late Process server;
  late Uri base;

  setUpAll(() async {
    if (skip != null) return;
    server = await Process.start('node', [_server.path, '--port', '0']);
    final ready = Completer<int>();
    server.stdout.transform(utf8.decoder).listen((text) {
      final match = RegExp(r'listening on (\d+)').firstMatch(text);
      if (match != null && !ready.isCompleted) {
        ready.complete(int.parse(match.group(1)!));
      }
    });
    server.stderr.drain<void>();
    final port = await ready.future.timeout(const Duration(seconds: 20));
    base = Uri.parse('http://127.0.0.1:$port');
  });

  tearDownAll(() {
    if (skip == null) server.kill();
  });

  Future<Object?> post(String path, Map<String, Object?> body) async {
    final reply = await ioLicenceHttp(base.replace(path: path), {
      for (final e in body.entries) e.key: '${e.value}',
    });
    return reply.body;
  }

  Future<String> keyMailedTo(String email, {int index = -1}) async {
    final mails = (await post('/_dev/mail', {'to': email}))! as List;
    final text =
        (mails[index < 0 ? mails.length + index : index] as Map)['text'];
    return _keyPattern.firstMatch('$text')!.group(0)!;
  }

  var next = 0;
  LicenceController studio() => LicenceController(
    config: LicenceConfig.parse(url: base.toString()),
    keyStore: MemoryKeyStore(),
    provider: LocalLicenceProvider(base),
    // Each window here stands for another computer.
    newMachineId: () => 'e2e${next++}'.padRight(32, '0'),
  );

  test(
    'AC-034E-13 trial, purchase, machine limit, release and refund end to end',
    () async {
      const email = 'e2e@example.com';
      final a = studio();
      await a.load();

      // Trial: the key goes by email, never in the response.
      expect(await a.startTrial(email), isTrue);
      final trialKey = await keyMailedTo(email);
      await a.activate(trialKey);
      expect(a.effective.state, LicenceState.trial);
      final trialDays = a.effective.endsAt!
          .difference(DateTime.now().toUtc())
          .inHours;
      expect(trialDays, inInclusiveRange(13 * 24, 14 * 24));

      // One trial per machine.
      expect(await a.startTrial('other@example.com'), isFalse);
      expect(a.message!.text, contains('already used'));

      // Buy 12 months: a new key replaces the trial key.
      final checkout =
          (await post('/api/pay/checkout', {
                'email': email,
                'plan': 'year',
                'provider': 'mock',
              }))!
              as Map;
      expect(
        await post('/_dev/pay', {'orderRef': checkout['orderRef']}),
        containsPair('applied', true),
      );
      final paidKey = await keyMailedTo(email);
      expect(paidKey, isNot(trialKey));
      await a.checkNow();
      expect(a.effective.reason, LicenceReason.invalid);
      await a.activate(paidKey);
      expect(a.effective.state, LicenceState.pro);
      expect(a.lastResult!.paidMonths, 12);
      expect(a.lastResult!.status, LicenceStatus.activeNotRenewing);

      // Two machines per key: a third is refused with a way out.
      final b = studio();
      await b.load();
      await b.activate(paidKey);
      expect(b.effective.state, LicenceState.pro);
      final c = studio();
      await c.load();
      await c.activate(paidKey);
      expect(c.hasKey, isFalse);
      expect(c.message!.text, contains('2 machines'));

      // Releasing one machine frees the slot.
      expect(await a.deactivate(), isTrue);
      await c.activate(paidKey);
      expect(c.effective.state, LicenceState.pro);

      // A refund revokes the key at the next check, with no grace.
      await post('/_dev/pay', {
        'orderRef': checkout['orderRef'],
        'status': 'refunded',
      });
      await c.checkNow();
      expect(c.effective.state, LicenceState.lapsed);
      expect(c.effective.reason, LicenceReason.revoked);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
