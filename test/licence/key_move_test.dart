import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/src/licence/key_store.dart';
import 'package:xeasy_studio/src/licence/licence_config.dart';
import 'package:xeasy_studio/src/licence/licence_controller.dart';
import 'package:xeasy_studio/src/licence/machine_identity.dart';
import 'package:xeasy_studio/src/licence/supabase_licence_provider.dart';

const _day = 86400000;
final _future = DateTime.now().toUtc().millisecondsSinceEpoch + 200 * _day;

Map<String, Object?> _active({String name = 'My PC', bool moved = false}) => {
  'status': 'active',
  'plan': 'pro',
  'expiresAt': _future,
  'paidMonths': 12,
  'maxMachines': 1,
  'machines': [
    {'name': name, 'os': 'Windows', 'lastSeen': _future, 'thisPc': true},
  ],
  if (moved) 'moved': true,
};

Map<String, Object?> _busy({required bool canMove, int? availableAt}) => {
  'status': 'too_many_machines',
  'max': 1,
  'inUse': [
    {
      'name': 'Office PC',
      'os': 'Windows 11',
      'lastSeen': 1790000000000,
      'thisPc': false,
    },
  ],
  'canMove': canMove,
  'moveAvailableAt': availableAt,
  'moves': canMove ? 0 : 1,
};

void main() {
  late List<Map<String, Object?>> sent;
  late List<Map<String, String>> headers;
  late Map<String, Map<String, Object?>> answers; // by action
  late bool offline;
  late MemoryKeyStore store;
  late LicenceController licence;

  setUp(() {
    sent = [];
    headers = [];
    answers = {};
    offline = false;
    store = MemoryKeyStore();
    final config = LicenceConfig.parse(
      supabaseUrl: 'https://x.supabase.co',
      supabaseKey: 'sb_publishable_x',
    );
    licence = LicenceController(
      config: config,
      keyStore: store,
      newMachineId: () => 'a' * 64,
      provider: SupabaseLicenceProvider(
        baseUrl: config.supabaseUrl!,
        publishableKey: 'sb_publishable_x',
        pc: () => (name: 'My PC', os: 'Windows'),
        http: (url, body, h) async {
          sent.add(body);
          headers.add(h);
          if (offline) throw Exception('offline');
          final answer = answers[body['action']] ?? answers['*'];
          return (status: 200, body: answer);
        },
      ),
    );
  });

  test('activate binds this PC and shows its name', () async {
    answers['*'] = _active();
    await licence.activate('ABCD-EFGH-IJKL');
    expect(licence.hasKey, isTrue);
    expect(licence.lastResult?.pcName, 'My PC');
    expect(sent.single['action'], 'activate');
    expect(sent.single['machineId'], 'a' * 64);
    expect(supabaseKeyFields.containsAll(sent.single.keys), isTrue);
    expect(headers.single.keys.toSet(), {'apikey', 'content-type'});
    expect(await store.read(), 'ABCD-EFGH-IJKL');
  });

  test(
    'another PC holds it: offer a move, stay Free until it succeeds',
    () async {
      answers['*'] = _busy(canMove: true);
      await licence.activate('ABCD-EFGH-IJKL');
      expect(licence.hasKey, isFalse);
      expect(licence.moveOffer?.canMove, isTrue);
      expect(licence.message!.text, contains('Office PC'));
      expect(licence.message!.text, contains('Move it to this PC?'));

      answers['move'] = _active(moved: true);
      await licence.moveToThisPc();
      expect(sent.last['action'], 'move');
      expect(licence.hasKey, isTrue);
      expect(licence.moveOffer, isNull);
      expect(licence.message!.error, isFalse);
      expect(await store.read(), 'ABCD-EFGH-IJKL');
    },
  );

  test('30-day rule: no button, the date, and contact support', () async {
    answers['*'] = _busy(canMove: false, availableAt: 1792592000000);
    await licence.activate('ABCD-EFGH-IJKL');
    expect(licence.moveOffer?.canMove, isFalse);
    expect(licence.message!.text, contains('You can move it again on 2026-'));
    expect(licence.message!.text, contains('contact support'));
    await licence.moveToThisPc(); // nothing to send
    expect(sent, hasLength(1));
  });

  test('a move that is too early says why and changes nothing', () async {
    answers['*'] = _busy(canMove: true);
    await licence.activate('ABCD-EFGH-IJKL');
    answers['move'] = {
      'status': 'move_not_allowed',
      'max': 1,
      'inUse': (_busy(canMove: false)['inUse']),
      'canMove': false,
      'moveAvailableAt': 1792592000000,
      'moves': 1,
    };
    await licence.moveToThisPc();
    expect(licence.hasKey, isFalse);
    expect(licence.message!.text, contains('You can move it again on'));
    expect(licence.moveOffer?.canMove, isFalse);
  });

  test(
    'clear errors: wrong key, revoked, suspended, expired, offline',
    () async {
      Future<String> say(Map<String, Object?> answer) async {
        answers['*'] = answer;
        await licence.activate('ABCD-EFGH-IJKL');
        return licence.message!.text;
      }

      expect(await say({'status': 'invalid'}), contains('not valid'));
      expect(await say({'status': 'revoked'}), contains('revoked'));
      expect(await say({'status': 'suspended'}), contains('paused'));
      expect(
        await say({'status': 'expired', 'plan': 'pro', 'expiresAt': _future}),
        contains('expired'),
      );
      offline = true;
      expect(await say(_active()), contains('could not be reached'));
      expect(licence.hasKey, isFalse);
    },
  );

  test('the machine ID sent is a hash, never the raw ID', () {
    final hash = hashMachineId('7a0c-raw-guid');
    expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(hash, isNot(contains('7a0c')));
    expect(hashMachineId('7A0C-RAW-GUID'), hash);
    expect(hashMachineId('7a0c-raw-guid', salt: 'other'), isNot(hash));
  });
}
