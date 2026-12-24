/// Where the one container and its satellites live.
library;

import 'dart:io';

import 'container_file.dart';

class ContainerLocation {
  ContainerLocation({required String internalDir})
    : containerPath = '$internalDir/container',
      tempPath = '$internalDir/container.part',
      probePath = '$internalDir/container.probe',
      settingsFile = '$internalDir/install',
      attemptsFile = '$internalDir/attempts',
      attemptsTempPath = '$internalDir/attempts.part';

  /// The container's final path. Nothing else ever becomes the container.
  final String containerPath;

  /// The initialiser's scratch path; renamed onto [containerPath] on success.
  final String tempPath;

  final String probePath;

  final String settingsFile;

  /// The failure counter and destruction marker. Present only while destruction
  /// is armed — see `destruction_state.dart`.
  final String attemptsFile;

  /// The next version of [attemptsFile]; renamed onto it once complete.
  final String attemptsTempPath;

  /// Whether a container exists — by existence of its file alone.
  bool hasContainer() => File(containerPath).existsSync();

  /// Whether there is provably no container.
  bool containerIsAbsent() {
    try {
      File(containerPath).openSync().closeSync();
      return false;
    } on PathNotFoundException {
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A handle for the final path.
  File get containerFile => File(containerPath);

  /// The container open for writing, or `null` when none exists.
  Future<ContainerFile?> openOrNull() async =>
      hasContainer() ? ContainerFile.openWrite(File(containerPath)) : null;
}
