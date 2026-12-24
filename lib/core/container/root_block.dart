/// The `ROOT` block body.
library;

import 'dart:typed_data';

/// `space_flags`.
class SpaceFlags {
  const SpaceFlags(this.bits);

  final int bits;

  bool get hardwareBound => bits & 0x01 != 0;

  bool get burnClass => bits & 0x02 != 0;

  /// A property of the root, not of the space: opening the space through this
  /// root deletes `burn_key`. A burn-class space may not carry one, or it would
  /// destroy itself on being opened.
  bool get duressRoot => bits & 0x04 != 0;

  /// Whether the combination is one the format allows.
  bool get isCoherent => !(burnClass && duressRoot);

  @override
  String toString() => 'SpaceFlags(0x${bits.toRadixString(16)})';
}

/// A parsed `ROOT` body.
class RootBlock {
  const RootBlock({
    required this.formatVersion,
    required this.generation,
    required this.dek,
    required this.indexHead,
    required this.indexBlocks,
    required this.ownedBlocks,
    required this.flags,
    required this.createdProfile,
  });

  /// The format this space was written with — inside the ciphertext, which is
  /// the only place it can sit: a version in the clear would be a recognisable
  /// constant repeated across every container in the world.
  final int formatVersion;

  final int generation;

  /// The space's data encryption key — stored, not derived.
  final Uint8List dek;

  final int indexHead;
  final int indexBlocks;
  final int ownedBlocks;
  final SpaceFlags flags;
  final int createdProfile;

  static const int dekBytes = 32;

  /// The format this build writes.
  static const int currentVersion = 3;

  /// Every version [parse] accepts — exactly these, never a range.
  static const Set<int> readableVersions = <int>{2, 3};

  /// A duress root below it never existed — `ADD_DURESS_SECRET` was
  /// unimplemented while the snapshot form was specified — and reading one as a
  /// pointer would hand a DEK to the root locator as a KEK. Refused.
  static const int firstDuressPointerVersion = 3;

  /// `createdProfile` for `P0`, the only profile.
  static const int profileP0 = 0;

  /// A duress root: a pointer to the space, not a copy of it.
  factory RootBlock.duress({
    required Uint8List targetKek,
    required bool hardwareBound,
  }) => RootBlock(
    formatVersion: currentVersion,
    generation: 0,
    dek: targetKek,
    indexHead: 0,
    indexBlocks: 0,
    ownedBlocks: 0,
    flags: SpaceFlags(0x04 | (hardwareBound ? 0x01 : 0)),
    createdProfile: profileP0,
  );

  /// The KEK a duress root points at — the bytes in the `dek` position, under
  /// the name they carry in a duress root.
  Uint8List get targetKek {
    if (!flags.duressRoot) {
      throw StateError('not a duress root: its 32 bytes are a DEK');
    }
    return dek;
  }

  /// `u16 + u64 + 32 + u32 + u32 + u32 + u8 + u8`.
  static const int encodedBytes = 2 + 8 + dekBytes + 4 + 4 + 4 + 1 + 1;

  /// Parses a body, or returns `null` if it is not a coherent root.
  static RootBlock? parse(Uint8List body) {
    if (body.length < encodedBytes) return null;
    final data = ByteData.sublistView(body);
    var o = 0;

    final formatVersion = data.getUint16(o, Endian.little);
    o += 2;
    final generation = data.getUint64(o, Endian.little);
    o += 8;
    // A view, not a copy.
    final dek = Uint8List.sublistView(body, o, o + dekBytes);
    o += dekBytes;
    final indexHead = data.getUint32(o, Endian.little);
    o += 4;
    final indexBlocks = data.getUint32(o, Endian.little);
    o += 4;
    final ownedBlocks = data.getUint32(o, Endian.little);
    o += 4;
    final flags = SpaceFlags(data.getUint8(o));
    o += 1;
    final createdProfile = data.getUint8(o);

    if (!flags.isCoherent) return null;
    // Failing here is indistinguishable from a wrong secret — same `null`, same
    // envelope above — which is exactly the contract.
    if (!readableVersions.contains(formatVersion)) return null;
    if (flags.duressRoot && formatVersion < firstDuressPointerVersion) {
      return null;
    }

    return RootBlock(
      formatVersion: formatVersion,
      generation: generation,
      dek: dek,
      indexHead: indexHead,
      indexBlocks: indexBlocks,
      ownedBlocks: ownedBlocks,
      flags: flags,
      createdProfile: createdProfile,
    );
  }

  Uint8List encode() {
    if (dek.length != dekBytes) {
      throw ArgumentError('dek must be $dekBytes bytes');
    }
    final out = Uint8List(encodedBytes);
    final data = ByteData.sublistView(out);
    var o = 0;
    data.setUint16(o, formatVersion, Endian.little);
    o += 2;
    data.setUint64(o, generation, Endian.little);
    o += 8;
    out.setRange(o, o + dekBytes, dek);
    o += dekBytes;
    data.setUint32(o, indexHead, Endian.little);
    o += 4;
    data.setUint32(o, indexBlocks, Endian.little);
    o += 4;
    data.setUint32(o, ownedBlocks, Endian.little);
    o += 4;
    data.setUint8(o, flags.bits);
    o += 1;
    data.setUint8(o, createdProfile);
    return out;
  }

  /// Never renders the DEK, and never a block index.
  @override
  String toString() => 'RootBlock(v$formatVersion, gen $generation, $flags)';
}
