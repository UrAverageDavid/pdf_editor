import 'dart:math' as math;
import 'dart:ui';

import 'ink.dart';
import 'pen_preset.dart';

/// Version 2 geometry. Distances are extended once per confirmed sample. The
/// disposable preview may share the prefix but never contributes to taper length.
class InkGeometry {
  InkGeometry(this.points, this.size, this.width, this.style,
      {List<double>? distances, int? confirmedCount})
      : distances = distances ?? measure(points, size),
        confirmedCount = confirmedCount ?? points.length;
  final List<InkPoint> points;
  final Size size;
  final double width;
  final PenStyle style;
  final List<double> distances;
  final int confirmedCount;

  static List<double> measure(List<InkPoint> points, Size size,
      [List<double>? existing]) {
    final result = existing ?? <double>[];
    for (var i = result.length; i < points.length; i++) {
      result.add(i == 0 ? 0 : result.last +
        (points[i].inSize(size) - points[i - 1].inSize(size)).distance);
    }
    return result;
  }

  double get length => distances[confirmedCount - 1];
  double get taperLength => width * 4;

  /// End-exclusive boundary. Retain neighboring tangents and the entire physical
  /// taper in the mutable tail, even when a device sends many stationary samples.
  int get stableEnd {
    if (style.type != PenType.brush) return math.max(1, confirmedCount - 2);
    if (length < 2 * taperLength) return 1;
    var lo = 1, hi = math.max(1, confirmedCount - 2);
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (distances[mid] < length - taperLength) { lo = mid + 1; }
      else { hi = mid; }
    }
    return lo;
  }

  double baseWidth(int index) {
    final p = points[index];
    final response = switch (style.type) {
      PenType.ball => .3, PenType.fountain => .8,
      PenType.brush => 1.3, PenType.highlighter => 0,
    };
    final pressure = 1 + (p.pressure - .75) * 2 * style.pressureSensitivity * response;
    var nib = 1.0;
    if (style.type == PenType.fountain && confirmedCount > 1) {
      final i = math.min(index, confirmedCount - 1);
      final a = points[math.max(0, i - 1)].inSize(size);
      final b = points[math.min(confirmedCount - 1, i + 1)].inSize(size);
      final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
      nib = 1 - style.tipSharpness * .65 * math.cos(angle - math.pi / 4).abs();
    } else if (style.type == PenType.ball) {
      nib = 1 - style.tipSharpness * .2;
    }
    return width * math.max(.08, pressure) * nib;
  }

  double radius(double base, double distance) {
    var nib = 1.0;
    if (style.type == PenType.brush && length > 0) {
      final d = distance.clamp(0.0, length);
      final edge = (math.min(d, length - d) /
        math.min(taperLength, length / 2)).clamp(0.0, 1.0);
      // Smoothstep avoids a visible kink where the taper reaches full width.
      final eased = edge * edge * (3 - 2 * edge);
      nib = 1 - style.tipSharpness * .8 * (1 - eased);
    }
    return math.max(width * .04, base * nib / 2);
  }

  /// Filled ribbon around a midpoint quadratic. Width and tangent agree at
  /// adjacent segment boundaries; round caps cover cusps and zero-length input.
  Path segment(int index) {
    final a = points[index - 1].inSize(size);
    final b = points[index].inSize(size);
    final start = index == 1 ? a : (points[index - 2].inSize(size) + a) / 2;
    final last = index == points.length - 1;
    final end = last ? b : (a + b) / 2;
    final aw = baseWidth(index - 1), bw = baseWidth(index);
    final sw = index == 1 ? aw : (baseWidth(index - 2) + aw) / 2;
    final ew = last ? bw : (aw + bw) / 2;
    final ad = distances[index - 1], bd = distances[index];
    final sd = index == 1 ? ad : (distances[index - 2] + ad) / 2;
    final ed = last ? bd : (ad + bd) / 2;
    final steps = (((a - start).distance + (end - a).distance) /
      (width * .25)).ceil().clamp(2, 128);
    final left = <Offset>[], right = <Offset>[];
    var firstRadius = 0.0, lastRadius = 0.0;
    for (var j = 0; j <= steps; j++) {
      final t = j / steps, u = 1 - t;
      final center = start * (u * u) + a * (2 * u * t) + end * (t * t);
      var tangent = (a - start) * u + (end - a) * t;
      if (tangent.distanceSquared < 1e-16) tangent = end - start;
      final normal = tangent.distanceSquared < 1e-16 ? const Offset(0, -1) :
        Offset(tangent.dy, -tangent.dx) / tangent.distance;
      final r = radius(sw * u * u + aw * 2 * u * t + ew * t * t,
        sd * u * u + ad * 2 * u * t + ed * t * t);
      if (j == 0) firstRadius = r;
      lastRadius = r;
      left.add(center + normal * r);
      right.add(center - normal * r);
    }
    final path = Path()..moveTo(left.first.dx, left.first.dy);
    for (final p in left.skip(1)) { path.lineTo(p.dx, p.dy); }
    path.arcToPoint(right.last, radius: Radius.circular(lastRadius));
    for (final p in right.reversed.skip(1)) { path.lineTo(p.dx, p.dy); }
    path.arcToPoint(left.first, radius: Radius.circular(firstRadius));
    return path..close();
  }
}
