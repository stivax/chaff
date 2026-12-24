/// The refusal channel of a root Back, and its negative controls.
@TestOn('vm')
library;

import 'package:chaff/core/platform/root_back.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// What `MainActivity.popSystemNavigator` sends, byte for byte.
  Future<void> send(String method) => messenger.handlePlatformMessage(
    'ua.chaff.notebook/rootback',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
    (_) {},
  );

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('the method name matches RootBackBridge.STAYED_IN_FRONT', () {
    expect(RootBack.stayedInFront, 'stayedInFront');
  });

  test('each refusal is one event, and a repeat is another', () async {
    final rootBack = RootBack();
    final seen = <void>[];
    final sub = rootBack.refusals.listen(seen.add);
    addTearDown(sub.cancel);

    await send(RootBack.stayedInFront);
    await settle();
    expect(seen, hasLength(1));

    // A second Back on a task Android still will not move.
    await send(RootBack.stayedInFront);
    await settle();
    expect(seen, hasLength(2));
  });

  test('any other method is not a refusal', () async {
    final rootBack = RootBack();
    final seen = <void>[];
    final sub = rootBack.refusals.listen(seen.add);
    addTearDown(sub.cancel);

    await send('popRoute');
    await send('stayedinfront');
    await settle();
    expect(seen, isEmpty);
  });

  test('a refusal before anyone listens is dropped, not replayed', () async {
    // Cold start: Back before `runApp` can be refused with no shell yet.
    // Replaying it into the first listener would leave a session the user
    // opened afterwards.
    final rootBack = RootBack();
    await send(RootBack.stayedInFront);
    await settle();

    final seen = <void>[];
    final sub = rootBack.refusals.listen(seen.add);
    addTearDown(sub.cancel);
    await settle();
    expect(seen, isEmpty);
  });
}
