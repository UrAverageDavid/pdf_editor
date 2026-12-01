// flutter test tool/ink_prediction_replay_test.dart --reporter expanded
// Add --dart-define=INK_TRACE_FILE=/path/to/capture.log to replay captured input.
// Add --dart-define=INK_LATENCY_MS=8 for an estimated/measured input-display delay.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/features/annotations/ink.dart';
import 'package:papertrail/features/annotations/ink_filter.dart';
import 'package:papertrail/features/annotations/ink_predictor.dart';
import 'package:papertrail/features/annotations/ink_trace.dart';
import 'package:papertrail/features/annotations/pen_preset.dart';

void main() {
  test('compare prediction error using identical input and presentation delay', () {
    const file = String.fromEnvironment('INK_TRACE_FILE');
    final delay = double.parse(const String.fromEnvironment('INK_LATENCY_MS', defaultValue: '15'));
    expect(delay.isFinite && delay >= 0 && delay <= 100, isTrue);
    final traces = <({String name, List<InkPoint> points})>[];
    if (file.isNotEmpty) {
      for (final line in File(file).readAsLinesSync()) {
        final start = line.indexOf(InkTrace.prefix);
        if (start < 0) continue;
        final data = jsonDecode(line.substring(start + InkTrace.prefix.length)) as Map;
        final points = <InkPoint>[];
        for (final row in data['points'] as List) {
          final p = InkPoint((row[0] as num).toDouble(), (row[1] as num).toDouble(),
            (row[2] as num).toDouble(), (row[3] as num).toInt());
          if (!p.x.isFinite || !p.y.isFinite || !p.pressure.isFinite) continue;
          if (points.isEmpty || p.timeMicros > points.last.timeMicros) points.add(p);
        }
        if (points.length >= 3) traces.add((name: '${data['source']}-${traces.length}', points: points));
      }
    } else {
      for (final hz in [60, 120, 240, 480]) {
        for (final shape in ['line', 'loop', 'corner', 'stop']) {
          traces.add((name: '$shape-${hz}Hz', points: List.generate(hz + 1, (i) {
            final t = i / hz;
            final Offset p = switch (shape) {
              'line' => Offset(500 * t, 0),
              'loop' => Offset(15 * math.cos(t * 4 * math.pi), 15 * math.sin(t * 4 * math.pi)),
              'corner' => t < .5 ? Offset(500 * t, 0) : Offset(250, 500 * (t - .5)),
              _ => Offset(500 * math.min(t, .5), 0),
            };
            return InkPoint(p.dx, p.dy, .75, (t * 1000000).round());
          })));
        }
      }
    }
    expect(traces, isNotEmpty, reason: 'No valid trace lines found');
    stdout.writeln('Input-to-display delay assumption: ${delay}ms. '
      '${file.isEmpty ? "Synthetic input" : "Captured input"}; this is not a hardware latency measurement.');
    stdout.writeln('trace,mode,interval_p50_ms,tip_rms_px,tip_p95_px,prediction_correction_p95_px,prediction_correction_max_px');
    for (final trace in traces) {
      final input = trace.points;
      Offset? at(int micros) {
        if (micros < input.first.timeMicros || micros > input.last.timeMicros) return null;
        var lo = 0, hi = input.length - 1;
        while (lo < hi) {
          final mid = (lo + hi) ~/ 2;
          if (input[mid].timeMicros < micros) { lo = mid + 1; } else { hi = mid; }
        }
        final b = input[lo], a = input[math.max(0, lo - 1)];
        if (a.timeMicros == b.timeMicros) return Offset(b.x, b.y);
        final t = (micros - a.timeMicros) / (b.timeMicros - a.timeMicros);
        return Offset(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
      }
      final intervals = [for (var i = 1; i < input.length; i++)
        (input[i].timeMicros - input[i - 1].timeMicros) / 1000];
      for (final mode in InkPrediction.values) {
        final predictor = InkPredictor(mode: mode), filter = InkFilter();
        final errors = <double>[], corrections = <double>[];
        for (final point in input) {
          final raw = Offset(point.x, point.y);
          final filtered = filter.add(raw, point.pressure, point.timeMicros, const Size(1, 1));
          final prediction = predictor.add(raw, point.timeMicros, const Size(1, 1), filtered.pressure);
          final tip = prediction.isEmpty ? filtered : prediction.last;
          final future = at(point.timeMicros + (delay * 1000).round());
          if (future != null) errors.add((Offset(tip.x, tip.y) - future).distance);
          if (prediction.isNotEmpty) {
            final actual = at(tip.timeMicros);
            if (actual != null) corrections.add((Offset(tip.x, tip.y) - actual).distance);
          }
        }
        double percentile(List<double> data, double fraction) {
          if (data.isEmpty) return 0;
          final sorted = [...data]..sort();
          return sorted[((sorted.length - 1) * fraction).round()];
        }
        final rms = errors.isEmpty ? 0.0 : math.sqrt(errors.fold<double>(0, (sum, e) => sum + e * e) / errors.length);
        expect(rms.isFinite, isTrue);
        stdout.writeln('${trace.name},${mode.name},'
          '${percentile(intervals, .5).toStringAsFixed(3)},${rms.toStringAsFixed(3)},'
          '${percentile(errors, .95).toStringAsFixed(3)},${percentile(corrections, .95).toStringAsFixed(3)},'
          '${percentile(corrections, 1).toStringAsFixed(3)}');
      }
    }
  });
}
