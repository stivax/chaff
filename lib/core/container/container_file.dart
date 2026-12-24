/// The boundary is not tidiness.
library;

import 'dart:io';
import 'dart:typed_data';

import '../crypto/libsodium_bindings.dart' show saltBytes;
import 'geometry.dart';

/// Random access to the block grid.
class ContainerFile {
  ContainerFile._(this._file, this.geometry, this.path);

  final RandomAccessFile _file;
  final ContainerGeometry geometry;

  /// Where this container is on disk.
  final String path;

  bool _closed = false;

  /// Opens an existing container for reading and writing.
  static Future<ContainerFile> openWrite(File file) async {
    final length = await file.length();
    if (length % blockBytes != 0 || length == 0) {
      throw const ContainerGeometryMismatch();
    }
    final raf = await file.open(mode: FileMode.append);
    return ContainerFile._(
      raf,
      ContainerGeometry(sizeBytes: length),
      file.path,
    );
  }

  /// Creates an exactly-sized empty file and opens it for writing.
  static Future<ContainerFile> createWrite(File file, int sizeBytes) async {
    final raf = await file.open(mode: FileMode.write);
    try {
      await raf.truncate(sizeBytes);
      final geometry = ContainerGeometry(sizeBytes: sizeBytes);
      return ContainerFile._(raf, geometry, file.path);
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  /// Opens an existing container read-only.
  static Future<ContainerFile> openRead(File file) async {
    final length = await file.length();
    if (length % blockBytes != 0 || length == 0) {
      throw const ContainerGeometryMismatch();
    }
    final raf = await file.open();
    return ContainerFile._(
      raf,
      ContainerGeometry(sizeBytes: length),
      file.path,
    );
  }

  /// How many block reads have been issued through this handle.
  int get blocksRead => _blocksRead;
  int _blocksRead = 0;

  /// The last operation issued on [_file]; every new one runs after it.
  Future<void> _tail = Future<void>.value();

  /// Runs [op] after every operation already issued, and passes its result and
  /// its error through. A failed operation does not stall the chain: the caller
  /// gets the error, the next operation still runs.
  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Reads one block.
  Future<Uint8List> readBlock(int index) {
    _assertOpen();
    _blocksRead++;
    return _serial(() async {
      await _file.setPosition(geometry.offsetOf(index));
      final bytes = await _file.read(blockBytes);
      if (bytes.length != blockBytes) {
        throw const ContainerGeometryMismatch();
      }
      return Uint8List.fromList(bytes);
    });
  }

  /// The container-wide Argon2id salt: the first 16 bytes of block 0.
  Future<Uint8List> readSalt() async {
    final block = await readBlock(geometry.entropyBlock);
    return Uint8List.sublistView(block, 0, saltBytes);
  }

  /// Writes one block.
  Future<void> writeBlock(int index, Uint8List bytes) async {
    _assertOpen();
    if (bytes.length != blockBytes) {
      throw ArgumentError('a block is $blockBytes bytes, got ${bytes.length}');
    }
    await _serial(() async {
      await _file.setPosition(geometry.offsetOf(index));
      await _file.writeFrom(bytes);
    });
  }

  /// Forces buffered writes to the device.
  Future<void> flush() async {
    _assertOpen();
    await _serial(_file.flush);
  }

  /// Closes the handle after every operation already issued on it, so a read
  /// still in flight finishes rather than landing on a closed file.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _serial(_file.close);
  }

  void _assertOpen() {
    if (_closed) throw StateError('ContainerFile used after close');
  }
}

/// The file is not a whole number of blocks.
class ContainerGeometryMismatch implements Exception {
  const ContainerGeometryMismatch();

  @override
  String toString() => 'ContainerGeometryMismatch';
}
