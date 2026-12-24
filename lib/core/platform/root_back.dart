/// A root Back that Android refused to send behind.
library;

import 'dart:async';

import 'package:flutter/services.dart';

class RootBack {
  RootBack({
    MethodChannel channel = const MethodChannel('ua.chaff.notebook/rootback'),
  }) : _channel = channel {
    _channel.setMethodCallHandler(_onCall);
  }

  /// The method `RootBackBridge.STAYED_IN_FRONT` sends.
  static const String stayedInFront = 'stayedInFront';

  final MethodChannel _channel;

  /// One event per refused move. Broadcast: a refusal before the shell exists
  /// (cold start, before `runApp`) has no space to leave and is dropped rather
  /// than replayed into a later session.
  Stream<void> get refusals => _refusals.stream;
  final _refusals = StreamController<void>.broadcast();

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method != stayedInFront) return null;
    if (_refusals.hasListener) _refusals.add(null);
    return null;
  }
}
