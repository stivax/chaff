/// Returning `null` is a real, correct state and not a stub.
library;

import '../container/container_file.dart';
import '../container/container_location.dart';

abstract interface class ContainerSource {
  /// The container, or `null` when none exists yet.
  Future<ContainerFile?> open();
}

class InternalStorageContainerSource implements ContainerSource {
  const InternalStorageContainerSource({required ContainerLocation location})
    : _location = location;

  final ContainerLocation _location;

  @override
  Future<ContainerFile?> open() => _location.openOrNull();
}
