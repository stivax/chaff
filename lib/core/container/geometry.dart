/// The block grid: constants, regions, and the arithmetic over them.
library;

/// Every block on disk is exactly this many bytes.
const int blockBytes = 65536;

/// XChaCha20's extended nonce.
const int nonceBytes = 24;

/// Poly1305 authenticator.
const int tagBytes = 16;

/// Derived: what is left for the encrypted payload.
const int payloadBytes = blockBytes - nonceBytes - tagBytes; // 65 496

/// Root candidate positions probed per generation.
const int probeDepth = 8;

/// Two alternating root generations.
const int rootGenerations = 2;

/// Two bitmap generations, one block each, at the end of the grid.
const int bitmapBlocks = 2;

/// The sizes offered at install, in bytes.
const List<int> containerSizes = <int>[
  1 * 1024 * 1024 * 1024,
  2 * 1024 * 1024 * 1024,
  4 * 1024 * 1024 * 1024,
  8 * 1024 * 1024 * 1024,
];

/// The block grid of one container.
class ContainerGeometry {
  ContainerGeometry({required this.sizeBytes})
    : assert(sizeBytes % blockBytes == 0, 'size must be a whole block count');

  final int sizeBytes;

  /// `TOTAL_BLOCKS`.
  int get totalBlocks => sizeBytes ~/ blockBytes;

  /// The three subtracted blocks are block 0 and the two bitmap blocks.
  int get baseBlocks {
    final ceiling = totalBlocks - 1 - bitmapBlocks;
    return ceiling < 16384 ? ceiling : 16384;
  }

  int get entropyBlock => 0;

  /// First and last index of the base region, inclusive.
  int get baseRegionStart => 1;
  int get baseRegionEnd => baseBlocks;

  /// The general region, empty when [baseBlocks] covers the whole grid.
  int get generalRegionStart => baseBlocks + 1;
  int get generalRegionEnd => totalBlocks - bitmapBlocks - 1;
  bool get hasGeneralRegion => generalRegionStart <= generalRegionEnd;

  /// Bitmap block for generation [g] (0 or 1).
  int bitmapBlock(int g) {
    if (g < 0 || g >= bitmapBlocks) {
      throw ArgumentError.value(g, 'g', 'generation out of range');
    }
    return totalBlocks - bitmapBlocks + g;
  }

  /// Byte offset of block [index] in the container file.
  int offsetOf(int index) {
    if (index < 0 || index >= totalBlocks) {
      throw RangeError.index(
        index,
        this,
        'index',
        'block out of range',
        totalBlocks,
      );
    }
    return index * blockBytes;
  }

  /// Whether a `ROOT` may live at [index] — base region only.
  bool isRootPosition(int index) =>
      index >= baseRegionStart && index <= baseRegionEnd;

  @override
  String toString() =>
      'ContainerGeometry(size: $sizeBytes, '
      'blocks: $totalBlocks, base: $baseBlocks)';
}
