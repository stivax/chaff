/// Stops a field at a byte count, at the keystroke.
library;

import 'dart:convert';

import 'package:flutter/services.dart';

class ByteLimitFormatter extends TextInputFormatter {
  const ByteLimitFormatter(this.maximumBytes);

  final int maximumBytes;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (utf8.encode(newValue.text).length <= maximumBytes) return newValue;
    // The old value, unchanged: the keystroke simply does not appear. No
    // message, no shake, no counter turning red — a field at its limit must
    // look like a field that has stopped accepting text, and nothing more.
    return oldValue;
  }
}
