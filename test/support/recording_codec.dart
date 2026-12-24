/// A [BlockCodec] that keeps every payload it opened, for asserting wipes.
library;

import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/keys/secure_key.dart';

class RecordingCodec extends BlockCodec {
  RecordingCodec({required super.crypto});

  final List<BlockPayload> opened = <BlockPayload>[];

  /// Every payload that authenticated as a `ROOT`.
  Iterable<BlockPayload> get roots =>
      opened.where((p) => p.type == BlockType.rootBlock);

  @override
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  }) {
    final payload = super.open(
      key: key,
      block: block,
      onAuthenticated: onAuthenticated,
    );
    if (payload != null) opened.add(payload);
    return payload;
  }
}

/// Whether every byte of [body] is zero.
bool isWiped(Uint8List body) => body.every((b) => b == 0);
