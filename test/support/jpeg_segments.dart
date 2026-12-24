/// Reading a JPEG's segment markers, and two fixtures to read.
library;

import 'dart:convert';
import 'dart:typed_data';

/// `APP1` — where EXIF and XMP live.
const int jpegApp1 = 0xE1;

/// `APP0` — JFIF. Density units and a version, no identity.
const int jpegApp0 = 0xE0;

/// `APP2` — ICC profiles, and where a maker note can hide.
const int jpegApp2 = 0xE2;

/// `COM` — a free-text comment segment.
const int jpegComment = 0xFE;

/// The markers of every segment from `SOI` up to and including `SOS`.
List<int>? jpegSegments(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  final markers = <int>[];
  var i = 2;
  while (i + 1 < bytes.length) {
    if (bytes[i] != 0xFF) return null;
    final marker = bytes[i + 1];
    markers.add(marker);
    if (marker == 0xDA) return markers; // SOS: entropy-coded data follows.
    if (i + 3 >= bytes.length) return null;
    final length = (bytes[i + 2] << 8) | bytes[i + 3];
    if (length < 2) return null;
    i += 2 + length;
  }
  return null;
}

/// A 16×12 JPEG carrying no `APP1`, `APP2` or `COM`.
final Uint8List cleanJpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUG'
  'CQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgE'
  'BAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ'
  'EBAQEBD/wAARCAAMABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQF'
  'BgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEI'
  'I0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNk'
  'ZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLD'
  'xMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEB'
  'AQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJB'
  'UQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZH'
  'SElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaan'
  'qKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oA'
  'DAMBAAIRAxEAPwDwfw98FPu/6J/47Xpvh74Kfd/0T/x2vobw94U0X5f9Gr07w94U0X5f'
  '9Gr9D8XeP8V+836ng+Cnihjf3e/Q/9k=',
);

/// The negative control. It exists so a test that finds no `APP1` in
/// [cleanJpeg] is evidence rather than a tautology: the same walker, on this
/// input, must find one.
final Uint8List exifJpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/4QBQRXhpZgAATU0AKgAAAAgAAwEPAAIAAAAOAAAA'
  'MgEQAAIAAAAIAAAAQAESAAMAAAABAAYAAAAAAABBQ01FIFBob25lIENvAE1vZGVsIFgA'
  '/9sAQwADAgICAgIDAgICAwMDAwQGBAQEBAQIBgYFBgkICgoJCAkJCgwPDAoLDgsJCQ0R'
  'DQ4PEBAREAoMEhMSEBMPEBAQ/9sAQwEDAwMEAwQIBAQIEAsJCxAQEBAQEBAQEBAQEBAQ'
  'EBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ/8AAEQgADAAQAwEiAAIR'
  'AQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMF'
  'BQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBka'
  'JSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeI'
  'iYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk'
  '5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//E'
  'ALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1Lw'
  'FWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpz'
  'dHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJ'
  'ytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/aAAwDAQACEQMRAD8A8H8PfBT7v+if'
  '+O16b4e+Cn3f9E/8dr6G8PeFNF+X/Rq9O8PeFNF+X/Rq/Q/F3j/FfvN+p4Pgp4oY393v'
  '0P/Z',
);
