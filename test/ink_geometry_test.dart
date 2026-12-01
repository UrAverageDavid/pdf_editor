import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/features/annotations/ink.dart';
import 'package:papertrail/features/annotations/ink_filter.dart';
import 'package:papertrail/features/annotations/ink_geometry.dart';
import 'package:papertrail/features/annotations/ink_painter.dart';
import 'package:papertrail/features/annotations/ink_predictor.dart';
import 'package:papertrail/features/annotations/pen_preset.dart';

import 'ink_painter_test.dart' show rasterize, expectLiveMatchesStored;

void main() {
  const size = Size(100, 100);
  test('legacy styles preserve geometry; only new ink adopts version two', () {
    final legacy = PenStyle.fromJson({'type': 'brush',
      'pressureSensitivity': .8, 'tipSharpness': .7});
    expect(legacy.geometryVersion, 1);
    expect(legacy.stabilization, InkStabilization.low);
    expect(legacy.prediction, InkPrediction.standard);
    expect(PenStyle.fromJson(legacy.toJson()).geometryVersion, 1);
    expect(legacy.forNewStroke.geometryVersion, 2);
    final modern = PenStyle.fromJson(const PenStyle(
      stabilization: InkStabilization.high, prediction: InkPrediction.short).toJson());
    expect(modern.stabilization, InkStabilization.high);
    expect(modern.prediction, InkPrediction.short);
    for (final invalid in [
      {'geometryVersion': 3}, {'stabilization': 'extreme'}, {'prediction': 'unknown'},
    ]) {
      expect(() => PenStyle.fromJson({...modern.toJson(), ...invalid}), throwsFormatException);
    }
  });

  test('pressure changes width continuously inside a single curve', () async {
    final pixels = await rasterize((canvas) => StrokeSmoother.paint(canvas, size,
      const [InkPoint(.1, .5, .1, 0), InkPoint(.9, .5, 1, 10000)],
      16, const Color(0xff000000), penStyle: const PenStyle(
        type: PenType.brush, pressureSensitivity: 1, tipSharpness: 0)), size);
    int coverage(int x) => [for (var y = 0; y < 100; y++) pixels[(y * 100 + x) * 4 + 3]]
      .where((alpha) => alpha > 127).length;
    expect(coverage(30), lessThan(coverage(50)));
    expect(coverage(50), lessThan(coverage(70)));
  });

  test('brush taper is spatial, scale invariant and independent of predictions', () {
    for (final count in [9, 61, 121, 241, 481]) {
      final points = List.generate(count, (i) => InkPoint(.1 + .8 * i / (count - 1), .5, .75, i));
      for (final scale in [.5, 1.0, 3.0]) {
        final geometry = InkGeometry(points, size * scale, 10 * scale,
          const PenStyle(type: PenType.brush, tipSharpness: 1));
        expect(geometry.radius(10 * scale, 0) / scale, closeTo(1, 1e-6));
        expect(geometry.radius(10 * scale, 20 * scale) / scale, closeTo(3, 1e-6));
        expect(geometry.radius(10 * scale, 40 * scale) / scale, closeTo(5, 1e-6));
        final preview = InkGeometry([...points, const InkPoint(1.2, .5, .75, 500)],
          size * scale, 10 * scale, geometry.style, confirmedCount: points.length);
        expect(preview.length, geometry.length);
        expect(preview.radius(10 * scale, 80 * scale) / scale, closeTo(1, 1e-6));
      }
    }
  });

  test('dense slow brush tails stay mutable beyond eight samples', () async {
    final ink = ActiveInk()..page = 0..width = 4
      ..penStyle = const PenStyle(type: PenType.brush, tipSharpness: 1);
    for (final count in [150, 300, 400, 500]) {
      for (var i = ink.points.length; i < count; i++) {
        ink.points.add(InkPoint(.1 + i * .0015, .5, .75, i * 1000));
      }
      await expectLiveMatchesStored(ink, size);
      ink.prediction = [InkPoint(ink.points.last.x + .05, .5, .75, count * 1000 + 15000)];
      await expectLiveMatchesStored(ink, size);
      ink.prediction = const [];
    }
    ink.dispose();
  });

  test('translucent outlines remain uniform through segment overlaps and retracing', () async {
    final ink = ActiveInk()..page = 0..width = 10..color = 0x80000000
      ..penStyle = const PenStyle(type: PenType.ball, pressureSensitivity: 0, tipSharpness: 0);
    for (var i = 0; i <= 400; i++) {
      ink.points.add(InkPoint(.1 + .8 * (i <= 200 ? i : 400 - i) / 200, .5, .75, i));
    }
    await expectLiveMatchesStored(ink, size);
    final pixels = await rasterize((canvas) => ActiveInkPainter(ink, 0, 100).paint(canvas, size), size);
    for (final x in [20, 40, 60, 80]) {
      expect(pixels[(50 * 100 + x) * 4 + 3], inInclusiveRange(127, 129));
    }
    ink.dispose();
  });

  test('high-rate pressure uses the real interval and remains finite after bad clocks', () {
    final filter = InkFilter();
    filter.add(const Offset(50, 50), 0, 0, size);
    InkPoint? point;
    for (var i = 1; i <= 10; i++) {
      point = filter.add(const Offset(50, 50), 1, i * 1000, size);
    }
    final expected = 1 - math.pow(1 / (1 + 2 * math.pi * 8 * .001), 10);
    expect(point!.pressure, closeTo(expected, 1e-9));
    for (final time in [10000, 9000, 9001, 1000000]) {
      final next = filter.add(const Offset(51, 50), .5, time, size);
      expect(next.x.isFinite && next.pressure.isFinite, isTrue);
    }
  });

  test('higher stabilization rejects more jitter while retaining a spatial bound', () {
    final errors = <double>[];
    for (final level in InkStabilization.values) {
      final filter = InkFilter(stabilization: level);
      filter.add(const Offset(50, 50), .75, 0, size);
      var noise = 0.0;
      for (var i = 1; i < 500; i++) {
        final raw = Offset(50, 50 + (i.isEven ? .8 : -.8));
        final result = filter.add(raw, .75, i * 2000, size).inSize(size);
        noise += (result.dy - 50).abs();
        expect((result - raw).distance, lessThanOrEqualTo(2.00001));
      }
      errors.add(noise);
    }
    expect(errors[2], lessThan(errors[1]));
    expect(errors[1], lessThan(errors[0]));
  });

  test('prediction modes have bounded, selectable horizons at high sampling rates', () {
    for (final mode in InkPrediction.values) {
      for (final hz in [60, 120, 240, 480, 1000]) {
        final predictor = InkPredictor(mode: mode);
        var prediction = <InkPoint>[];
        for (var i = 0; i <= 10; i++) {
          final time = (i * 1000000 / hz).round();
          prediction = predictor.add(Offset(500 * time / 1000000, 0), time, size, .75);
        }
        if (mode == InkPrediction.off) { expect(prediction, isEmpty); }
        else {
          expect(prediction.last.timeMicros - (10000000 / hz).round(),
            closeTo(mode.seconds * 1000000, 1));
        }
      }
    }
  });
}
