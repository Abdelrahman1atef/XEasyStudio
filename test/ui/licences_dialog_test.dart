import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/features/licence/licences_dialog.dart';

import 'app_test.dart' show pumpStudio, go, settle;

void main() {
  late Directory app;
  setUp(() {
    app = Directory.systemTemp.createTempSync('studio-licences-');
    debugLicencesDirectory = app;
  });
  tearDown(() {
    debugLicencesDirectory = null;
    app.deleteSync(recursive: true);
  });

  test(
    'ShippedNotices reads NOTICE.txt and xcross/LICENSE next to the app',
    () {
      File(p.join(app.path, 'NOTICE.txt'))
          .writeAsStringSync('commercial product');
      Directory(p.join(app.path, 'xcross')).createSync();
      File(p.join(app.path, 'xcross', 'LICENSE'))
          .writeAsStringSync('GNU AGPL text');
      final shipped = ShippedNotices.read(app);
      expect(shipped.notice, 'commercial product');
      expect(shipped.engineLicence, 'GNU AGPL text');
      expect(
        ShippedNotices.read(Directory(p.join(app.path, 'nowhere'))).notice,
        isNull,
      );
    },
  );

  testWidgets(
    'Settings â†’ Licences and notices shows the source link, the AGPL text and the notices',
    (tester) async {
      File(p.join(app.path, 'NOTICE.txt'))
          .writeAsStringSync('NOTICE: commercial product, engine is AGPL');
      Directory(p.join(app.path, 'xcross')).createSync();
      File(p.join(app.path, 'xcross', 'LICENSE'))
          .writeAsStringSync('GNU AFFERO GENERAL PUBLIC LICENSE');
      final studio = await pumpStudio(tester, size: const Size(1500, 9000));
      await go(tester, 'Settings');
      await tester.tap(find.text('Licences and notices'));
      await settle(tester, 3);
      expect(find.text('The xcross engine (open source)'), findsOneWidget);
      expect(find.text('GNU AFFERO GENERAL PUBLIC LICENSE'), findsOneWidget);
      expect(
        find.text('NOTICE: commercial product, engine is AGPL'),
        findsOneWidget,
      );
      await tester.tap(find.text('Open the engine source'));
      await settle(tester, 2);
      expect(studio.launcher.opened, contains(engineSourceUrl));
      await tester.tap(find.text('Close'));
      await settle(tester, 6);
      expect(
        find.text('The xcross engine (open source)'),
        findsNothing,
        reason: 'the dialog is closed',
      );
    },
  );
}
