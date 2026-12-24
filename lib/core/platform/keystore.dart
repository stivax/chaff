library;

import 'package:flutter/services.dart';

import '../container/occupancy_store.dart' show OccupancyStore;
import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';

/// For honest copy only.
enum KeyBacking {
  /// A discrete secure element. Does not share the main SoC.
  strongbox,

  /// A TEE. Non-exportable all the same, but it shares the SoC and does not
  /// survive kernel compromise where a discrete element does.
  hardware,

  /// Not hardware at all. Reported so that a device without a keymaster is
  /// visible rather than silently indistinguishable from a TEE — nothing
  /// branches on it, but a claim built on it would be false.
  software;

  static KeyBacking parse(String value) => switch (value) {
    'strongbox' => KeyBacking.strongbox,
    'software' => KeyBacking.software,
    _ => KeyBacking.hardware,
  };
}

/// The three Keystore aliases, and there are never more.
enum KeystoreAlias {
  device('chaff.device'),

  hardware('chaff.hardware'),

  /// The only alias a burn replaces.
  burn('chaff.burn');

  const KeystoreAlias(this.alias);

  final String alias;
}

/// A refusal from the platform. Carries no cause.
class KeystoreUnavailable implements Exception {
  const KeystoreUnavailable();

  @override
  String toString() => 'KeystoreUnavailable';
}

/// Non-exportable HMAC keys, and the three operations they support.
class Keystore {
  Keystore({
    required SecureKeyAllocator allocator,
    MethodChannel channel = const MethodChannel('ua.chaff.notebook/keystore'),
  }) : _allocator = allocator,
       _channel = channel;

  final SecureKeyAllocator _allocator;
  final MethodChannel _channel;

  /// Creates every missing alias. Idempotent, silent, unconditional.
  Future<Map<KeystoreAlias, KeyBacking>> ensureKeys() async {
    final raw = await _invoke<Map<Object?, Object?>>('ensureKeys');
    return <KeystoreAlias, KeyBacking>{
      for (final a in KeystoreAlias.values)
        a: KeyBacking.parse(raw[a.alias]! as String),
    };
  }

  /// The aliases actually present, sorted.
  Future<List<String>> aliases() async =>
      (await _invoke<List<Object?>>('aliases')).cast<String>();

  /// `HMAC-SHA-256(key(alias), data)`, delivered into native memory.
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final transport = await _invoke<Uint8List>('hmac', <String, Object?>{
      'alias': alias.alias,
      'data': data,
    });
    final key = _allocator.allocate(transport.length);
    try {
      key.bytes.setAll(0, transport);
      return key;
    } catch (_) {
      key.dispose();
      rethrow;
    }
    // No attempt is made to overwrite `transport`.
  }

  /// `occupancy_key`, derived through the chip.
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) async {
    final ikm = await hmac(
      alias: KeystoreAlias.device,
      data: OccupancyStore.occupancyInfo,
    );
    final out = _allocator.allocate(32);
    try {
      crypto.hkdf(
        ikm: ikm,
        salt: Uint8List(0),
        info: OccupancyStore.occupancyInfo,
        out: out,
      );
      return out;
    } catch (_) {
      out.dispose();
      rethrow;
    } finally {
      ikm.dispose();
    }
  }

  /// The regeneration is not tidiness: without it the entry count drops, and a
  /// missing entry in a published format announces that a burn happened,
  /// converting a defence into evidence. The regenerated key opens nothing.
  Future<void> burn() => _invoke<void>('burn');

  /// How many times [burnVerified] tries before it gives up quietly.
  static const int burnAttempts = 3;

  /// What [burnVerified] asks the burn key to MAC, before and after. Fixed and
  /// public: it is a probe of whether the key changed, not a secret.
  static final Uint8List burnProbe = Uint8List.fromList(
    'chaff/v1/burn-check'.codeUnits,
  ).asUnmodifiableView();

  /// [burn], retried until the key has observably changed.
  Future<void> burnVerified() async {
    for (var attempt = 0; attempt < burnAttempts; attempt++) {
      SecureKey? before;
      try {
        before = await hmac(alias: KeystoreAlias.burn, data: burnProbe);
      } catch (_) {
        // An unreadable first MAC is a spent attempt, never a done burn. The
        // burn below still runs — it is the effect; this is only the
        // instrument.
      }
      try {
        await burn();
        final after = await hmac(alias: KeystoreAlias.burn, data: burnProbe);
        try {
          if (before != null && !_sameBytes(before.bytes, after.bytes)) return;
        } finally {
          after.dispose();
        }
      } catch (_) {
        // Another attempt.
      } finally {
        before?.dispose();
      }
    }
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// `DESTROY_CONTAINER`'s only irreversible half. The noise passes before it
  /// do not sanitise flash, so an old copy of the container can survive them.
  Future<void> replaceAllKeys() async {
    KeystoreUnavailable? refused;
    for (final alias in KeystoreAlias.values) {
      try {
        await _invoke<void>('replaceKey', <String, Object?>{
          'alias': alias.alias,
        });
      } on KeystoreUnavailable catch (e) {
        refused = e;
      }
    }
    if (refused != null) throw refused;
  }

  Future<T> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    try {
      final value = await _channel.invokeMethod<Object?>(method, args);
      return value as T;
    } on PlatformException {
      throw const KeystoreUnavailable();
    } on MissingPluginException {
      throw const KeystoreUnavailable();
    }
  }
}
