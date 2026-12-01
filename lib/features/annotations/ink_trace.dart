import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Opt-in raw-input capture for the replay tool. Never enabled or persisted in
/// normal builds. Emit once after a stroke, outside the input/rendering hot path.
class InkTrace {
  static const enabled = bool.fromEnvironment('PAPERTRAIL_INK_TRACE');
  static const prefix = 'PAPERTRAIL_INK_TRACE ';
  final _points = <List<num>>[];
  int? _origin;

  void reset() { _points.clear(); _origin = null; }
  void add(Offset position, double pressure, int micros) {
    if (!enabled) return;
    _origin ??= micros;
    _points.add([position.dx, position.dy, pressure, micros - _origin!]);
  }
  void finish() {
    if (enabled && _points.isNotEmpty) emit('flutter', _points);
    reset();
  }
  static void emit(String source, Object points) {
    if (enabled) debugPrint('$prefix${jsonEncode({'source': source, 'points': points})}', wrapWidth: null);
  }
}
