@TestOn('vm')
library;

import 'dart:io';

import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late SetupSettingsStore store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_settings');
    store = SetupSettingsStore(
      location: ContainerLocation(internalDir: tmp.path),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  File settingsFile() => File('${tmp.path}/install');

  group('SetupSettingsStore', () {
    test(
      'defaults: destruction OFF, standard press, chord exit',
      () => expect(store.load(), const SetupSettings.defaults()),
    );

    test('a round trip returns exactly what was saved', () async {
      const saved = SetupSettings(
        destructionArmed: true,
        longPress: LongPressMode.longer,
        quickExit: QuickExitMode.single,
      );
      expect(store.save(saved), isTrue);
      expect(
        settingsFile().lengthSync(),
        4,
        reason: 'the layout is four bytes, not a serialiser to grow',
      );
      expect(store.load(), saved);
    });

    for (final (name, bytes) in <(String, List<int>?)>[
      ('missing', null),
      ('short', [1, 1]),
      ('wrong version', [2, 0, 0, 0]),
      ('an impossible armed byte', [1, 7, 0, 0]),
      ('an unknown mode byte', [1, 1, 9, 9]),
      ('garbage', [0xDE, 0xAD, 0xBE, 0xEF]),
    ]) {
      test('$name degrades to the defaults that destroy nothing', () {
        if (bytes != null) settingsFile().writeAsBytesSync(bytes);
        expect(
          store.load(),
          const SetupSettings.defaults(),
          reason: '$bytes must never load as "armed"',
        );
      });
    }

    test('saving over a corrupt file repairs it', () {
      settingsFile().writeAsBytesSync([0xDE, 0xAD, 0xBE, 0xEF]);
      expect(
        store.load().destructionArmed,
        isFalse,
        reason: 'the premise: corruption degrades safely',
      );
      expect(
        store.save(
          const SetupSettings(
            destructionArmed: true,
            longPress: LongPressMode.standard,
            quickExit: QuickExitMode.chord,
          ),
        ),
        isTrue,
      );
      expect(store.load().destructionArmed, isTrue);
    });
  });
}
