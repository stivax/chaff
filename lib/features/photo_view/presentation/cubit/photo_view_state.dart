/// The photo viewer's states.
library;

import 'dart:typed_data';

sealed class PhotoViewState {
  const PhotoViewState();
}

/// Reading the object out of the container. The screen draws nothing yet.
class PhotoViewLoading extends PhotoViewState {
  const PhotoViewLoading();
}

/// The stored JPEG, ready to decode.
class PhotoViewReady extends PhotoViewState {
  const PhotoViewReady(this.bytes);

  final Uint8List bytes;
}

/// Something did not work. Rendered as the same nothing every failure is.
class PhotoViewFailure extends PhotoViewState {
  const PhotoViewFailure();
}

/// Leaving, for any reason. the record list is where this goes.
class PhotoViewClosed extends PhotoViewState {
  const PhotoViewClosed();
}
