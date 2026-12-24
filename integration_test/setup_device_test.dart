/// Real `INITIALISE_CONTAINER` on real hardware.
@Timeout(Duration(minutes: 15))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction;
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart'
    show RandomisedGrantPolicy;
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/platform/storage.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:chaff/features/unlock/presentation/widgets/confirm_control.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const int _oneGiB = 1024 * 1024 * 1024;

const String _secretText = 'пристрій будує контейнер';

const String _noteText = 'написано на пристрої поверх заповнення';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late Keystore keystore;
  late BlockCodec codec;
  late OccupancyStore store;
  late RootLocator locator;
  late CopyOnWriteWriter writer;
  late BlockKeyDeriver blockKeys;
  late ContainerLocation location;
  late ContainerInitialiser initialiser;

  Future<SecureKey> occupancyKey() => keystore.occupancyKey(crypto: crypto);

  void deleteScratch() {
    for (final path in <String>[location.containerPath, location.tempPath]) {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    }
  }

  setUpAll(() async {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    keystore = Keystore(allocator: allocator);
    store = OccupancyStore(codec: codec);
    locator = RootLocator(crypto: crypto, allocator: allocator);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);

    final dir = await AppStorage().containerDir();
    debugPrint('[setup_device] filesDir = $dir');
    expect(
      dir,
      startsWith('/data/user/0/ua.chaff.notebook/files'),
      reason:
          "The whole point: the container lives in INTERNAL storage, "
          'private to this UID and gone with an uninstall',
    );
    location = ContainerLocation(internalDir: dir);

    // Test scratch is removed so the run repeats.
    deleteScratch();

    initialiser = ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: store,
      fileTimes: FileTimes(),
    );
  });

  tearDownAll(() {
    allocator.disposeAll();
    deleteScratch();
  });

  SecureKey secretOf(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final key = allocator.allocate(bytes.length);
    key.bytes.setAll(0, bytes);
    return key;
  }

  String seconds(Stopwatch clock) =>
      '${(clock.elapsedMicroseconds / 1e6).toStringAsFixed(2)} s';

  // ── Accessibility half, carried here because this run drives the real shell
  // where the confirm control actually lives
  testWidgets('the rewritten confirm control still advertises its actions '
      '', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ConfirmControl(
              key: const Key('confirm'),
              semanticLabel: 'Підтвердити',
              onOpen: () {},
              onCreate: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final data = tester
        .getSemantics(find.byKey(const Key('confirm')))
        .getSemanticsData();
    expect(
      data.hasAction(SemanticsAction.longPress),
      isTrue,
      reason:
          'the RawGestureDetector rewrite dropped the advertised long '
          'press from the semantics node: on this device ACTION_LONG_CLICK '
          'is now absent and TalkBack, Voice Access and Switch Access have '
          'lost the only way to create a space',
    );
    expect(
      data.hasAction(SemanticsAction.tap),
      isTrue,
      reason: 'opening became unreachable to every accessibility service',
    );
    // `isButton` is a plain bool in this Flutter's SemanticsFlagsCollection
    // (unlike `isSelected`, which is a Tristate).
    expect(data.flagsCollection.isButton, isTrue);
    handle.dispose();
  });

  testWidgets(
    'setup builds a usable container here, and a space lives in it end to end',
    (_) async {
      await keystore.ensureKeys();

      var clock = Stopwatch()..start();
      final opened = await initialiser.initialise(
        target: File(location.containerPath),
        sizeBytes: _oneGiB,
        occupancyKey: occupancyKey,
      );
      clock.stop();
      expect(
        opened,
        isNotNull,
        reason: 'setup refused nothing on clean storage',
      );
      final ContainerFile container = opened!;
      addTearDown(container.close);
      debugPrint('[setup_device] fill + bitmap, 1 GiB: ${seconds(clock)}');

      expect(
        File(location.containerPath).lengthSync(),
        _oneGiB,
        reason: "exact length is the format's first fact about the disk",
      );

      final occKey = await occupancyKey();
      try {
        final loaded = await store.load(
          container: container,
          occupancyKey: occKey,
        );
        expect(
          loaded,
          isNotNull,
          reason:
              "a bitmap unreadable under the device's own key means the "
              'fill wrote noise even the product cannot read back',
        );
        expect(
          loaded!.bitmap.generation,
          1,
          reason: 'setup writes generation 0 into the block; save lands g1',
        );
      } finally {
        occKey.dispose();
      }

      KekDeriver kekDeriver() =>
          KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);
      SpaceOpener openerOf() => SpaceOpener(
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver(),
        locator: locator,
        codec: codec,
        burnClassKeys: () async {},
        budget: Duration.zero,
        sleep: (_) async {},
      );
      final wsOpener = SpaceWorkspaceOpener(
        reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        writer: writer,
        locator: locator,
        codec: codec,
        blockKeys: blockKeys,
        allocator: allocator,
        spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
        fileTimes: FileTimes(),
        budget: WriteBudget(),
      );

      final secret = secretOf(_secretText);
      OpenedSpace? space;
      try {
        final occ = await occupancyKey();
        try {
          space = await SpaceCreator(
            opener: openerOf(),
            crypto: crypto,
            allocator: allocator,
            kekDeriver: kekDeriver(),
            locator: locator,
            writer: writer,
            codec: codec,
            chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
            occupancy: store,
            spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
            fileTimes: FileTimes(),
            budget: Duration.zero,
            sleep: (_) async {},
          ).create(container: container, secret: secret, occupancyKey: occ);
        } finally {
          occ.dispose();
        }
      } finally {
        secret.dispose();
      }
      expect(
        space,
        isNotNull,
        reason: 'CREATE_SPACE accepts a freshly set up container',
      );

      final ws = (await wsOpener.open(
        container: container,
        space: space!,
        occupancyKey: occupancyKey,
      ))!;
      expect(
        ws.upsertNote(
          id: ws.newRecordId(),
          text: _noteText,
          now: DateTime.now(),
        ),
        isTrue,
      );
      clock = Stopwatch()..start();
      expect(await ws.commit(), isNotNull);
      clock.stop();
      debugPrint('[setup_device] create + note + commit: ${seconds(clock)}');
      // The workspace needs no teardown of its own — the OpenedSpace's dispose
      // is what closes the session (the suites do exactly this).
      space.dispose();
      await container.close();

      // ── reopen through the ONE seam `main()` wires
      clock = Stopwatch()..start();
      final viaShell = await InternalStorageContainerSource(
        location: location,
      ).open();
      clock.stop();
      expect(
        viaShell,
        isNotNull,
        reason:
            'existence of the renamed file must open exactly as the '
            'shell will see it',
      );
      addTearDown(viaShell!.close);
      debugPrint(
        '[setup_device] reopen through InternalStorageContainerSource: '
        '${seconds(clock)}',
      );

      final secretAgain = secretOf(_secretText);
      OpenedSpace? again;
      try {
        again = await openerOf().open(container: viaShell, secret: secretAgain);
      } finally {
        secretAgain.dispose();
      }
      expect(again, isNotNull, reason: 'the space authenticates after reopen');

      final reread = (await wsOpener.open(
        container: viaShell,
        space: again!,
        occupancyKey: occupancyKey,
      ))!;
      final notes = reread.contentRecords.whereType<NoteRecord>().toList();
      expect(notes, hasLength(1));
      expect(notes.single.text, _noteText);
      again.dispose();
      debugPrint('[setup_device] END-TO-END JOIN OK (setup → create → open)');
    },
  );
}
