/// Looking at one stored photograph.
library;

import 'dart:typed_data';

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';

abstract interface class PhotoViewRepository {
  /// The stored JPEG for [ref], or the one [Failure].
  Future<Either<Failure, Uint8List>> open(RecordRef ref);
}
