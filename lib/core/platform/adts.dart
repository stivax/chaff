/// Splitting an ADTS-framed AAC stream back into access units.
library;

import 'dart:typed_data';

/// `protection_absent = 1`, so no CRC and the header is 7 bytes.
const int adtsHeaderBytes = 7;

/// One AAC-LC access unit is 1024 samples, whatever the bitrate.
const int aacSamplesPerFrame = 1024;

/// Sampling rates by `samplingFrequencyIndex`, ISO/IEC 14496-3 Table 1.16.
const List<int> adtsSampleRates = <int>[
  96000,
  88200,
  64000,
  48000,
  44100,
  32000,
  24000,
  22050,
  16000,
  12000,
  11025,
  8000,
  7350,
  0,
  0,
  0,
];

/// One frame's position inside the stream that carried it.
class AdtsFrame {
  const AdtsFrame({required this.offset, required this.length});

  /// Where the header starts, from the beginning of the object.
  final int offset;

  /// Header and payload together — `aac_frame_length` as stored.
  final int length;

  /// The access unit alone, which is what a decoder is fed.
  int get payloadOffset => offset + adtsHeaderBytes;
  int get payloadLength => length - adtsHeaderBytes;
}

/// What one ADTS header says about the stream it opens.
class AdtsParameters {
  const AdtsParameters({
    required this.profile,
    required this.frequencyIndex,
    required this.channelConfiguration,
  });

  final int profile;
  final int frequencyIndex;
  final int channelConfiguration;

  int get sampleRate => adtsSampleRates[frequencyIndex];

  /// The `AudioSpecificConfig` these parameters describe.
  Uint8List get codecConfig {
    final objectType = profile + 1;
    return Uint8List.fromList(<int>[
      (objectType << 3) | (frequencyIndex >> 1),
      ((frequencyIndex & 0x01) << 7) | (channelConfiguration << 3),
    ]);
  }

  @override
  bool operator ==(Object other) =>
      other is AdtsParameters &&
      other.profile == profile &&
      other.frequencyIndex == frequencyIndex &&
      other.channelConfiguration == channelConfiguration;

  @override
  int get hashCode =>
      Object.hash(profile, frequencyIndex, channelConfiguration);
}

/// A whole stream, split.
class AdtsStream {
  const AdtsStream({required this.parameters, required this.frames});

  final AdtsParameters parameters;
  final List<AdtsFrame> frames;

  /// The recording's length as the frames describe it.
  Duration get duration => Duration(
    microseconds:
        frames.length * aacSamplesPerFrame * 1000000 ~/ parameters.sampleRate,
  );
}

/// Reads the header at [offset], or `null` if there is not one there.
AdtsParameters? readAdtsHeader(Uint8List bytes, int offset) {
  if (offset + adtsHeaderBytes > bytes.length) return null;
  // The syncword is twelve bits: `0xFF` then the top four of the next byte.
  if (bytes[offset] != 0xFF) return null;
  if ((bytes[offset + 1] & 0xF0) != 0xF0) return null;
  // Layer must be 00. A non-zero layer is MPEG-1/2 audio, not AAC, and
  // accepting it would parse a stream this decoder cannot play.
  if ((bytes[offset + 1] & 0x06) != 0) return null;

  final profile = (bytes[offset + 2] & 0xC0) >> 6;
  final frequencyIndex = (bytes[offset + 2] & 0x3C) >> 2;
  final channelConfiguration =
      ((bytes[offset + 2] & 0x01) << 2) | ((bytes[offset + 3] & 0xC0) >> 6);

  if (frequencyIndex > 12) return null;
  if (channelConfiguration < 1 || channelConfiguration > 7) return null;

  return AdtsParameters(
    profile: profile,
    frequencyIndex: frequencyIndex,
    channelConfiguration: channelConfiguration,
  );
}

/// `aac_frame_length` at [offset] — thirteen bits across three bytes.
int readAdtsFrameLength(Uint8List bytes, int offset) =>
    ((bytes[offset + 3] & 0x03) << 11) |
    (bytes[offset + 4] << 3) |
    ((bytes[offset + 5] & 0xE0) >> 5);

/// Splits [bytes], or returns `null` if it is not one whole ADTS stream.
AdtsStream? parseAdts(Uint8List bytes) {
  if (bytes.isEmpty) return null;

  final first = readAdtsHeader(bytes, 0);
  if (first == null) return null;

  final frames = <AdtsFrame>[];
  var offset = 0;
  while (offset < bytes.length) {
    final header = readAdtsHeader(bytes, offset);
    if (header == null) return null;
    if (header != first) return null;

    final length = readAdtsFrameLength(bytes, offset);
    // A frame shorter than its own header, or one that runs past the end, is
    // malformed. Checked before it is used as a stride, so a corrupt length
    // cannot make this loop spin or read out of bounds.
    if (length <= adtsHeaderBytes) return null;
    if (offset + length > bytes.length) return null;

    frames.add(AdtsFrame(offset: offset, length: length));
    offset += length;
  }

  if (frames.isEmpty) return null;
  return AdtsStream(parameters: first, frames: frames);
}

/// Splits an ADTS stream arriving in pieces, with a bound anyone can check.
class AdtsScanner {
  final BytesBuilder _carry = BytesBuilder();
  int _consumed = 0;
  int _pending = 0;
  AdtsParameters? _parameters;

  /// The parameters of the first frame seen, or `null` before any.
  AdtsParameters? get parameters => _parameters;

  /// Bytes held back because they do not yet form a whole frame.
  int get pendingBytes => _pending;

  /// Whether every byte fed so far ended on a frame boundary.
  bool get isComplete => _pending == 0;

  /// Frames completed by [chunk], or `null` if the stream is not ADTS.
  List<AdtsFrame>? add(Uint8List chunk) {
    _carry.add(chunk);
    final window = _carry.takeBytes();
    final out = <AdtsFrame>[];
    var offset = 0;

    while (true) {
      // Too few bytes to judge — carry them and wait. At most six.
      if (window.length - offset < adtsHeaderBytes) break;

      final header = readAdtsHeader(window, offset);
      // A whole header, and not one. More bytes cannot make these seven valid.
      if (header == null) return null;
      if (_parameters == null) {
        _parameters = header;
      } else if (header != _parameters) {
        return null;
      }

      final length = readAdtsFrameLength(window, offset);
      if (length <= adtsHeaderBytes) return null;
      // A whole frame is not here yet — carry it. Bounded by one frame.
      if (offset + length > window.length) break;

      out.add(AdtsFrame(offset: _consumed + offset, length: length));
      offset += length;
    }

    _consumed += offset;
    if (offset < window.length) {
      _carry.add(Uint8List.sublistView(window, offset));
    }
    _pending = window.length - offset;
    return out;
  }
}
