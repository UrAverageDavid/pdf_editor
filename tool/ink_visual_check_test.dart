// Optional visual QA: writes a comparison sheet to the system temp directory.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/features/annotations/ink.dart';
import 'package:papertrail/features/annotations/ink_painter.dart';
import 'package:papertrail/features/annotations/pen_preset.dart';

void main() {
  test('render visual comparison of saved stroke geometry', () async {
    const width = 1100.0, height = 780.0;
    final recorder = ui.PictureRecorder(), canvasSize = const Size(480, 120);
    final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
    void label(String text, Offset offset) {
      final painter = TextPainter(text: TextSpan(text: text,
        style: const TextStyle(color: Colors.black, fontSize: 18)), textDirection: TextDirection.ltr)..layout();
      painter.paint(canvas, offset);
    }
    label('Original geometry (existing notes)', const Offset(25, 20));
    label('Continuous width + spatial taper (new ink)', const Offset(565, 20));
    for (var row = 0; row < 5; row++) {
      final points = switch (row) {
        0 => const [InkPoint(.1, .5, .15, 0), InkPoint(.9, .5, 1, 10000)],
        1 => List.generate(160, (i) => InkPoint(.1 + .8 * i / 159,
          .5 + .27 * math.sin(i / 8), .75, i * 4000)),
        2 => List.generate(260, (i) => InkPoint(.1 + .8 * i / 259 + .03 * math.sin(i / 4),
          .5 + .3 * math.cos(i / 4), .75, i * 4000)),
        3 => const [InkPoint(.1, .5, .75, 0), InkPoint(.5, .5, .75, 1),
          InkPoint(.1, .5, .75, 2), InkPoint(.5, .5, .75, 3), InkPoint(.8, .25, .75, 4)],
        _ => List.generate(60, (i) => InkPoint(.1 + .8 * i / 59,
          .5 + .2 * math.sin(i / 8), .5 + .3 * math.sin(i / 5), i * 4000)),
      };
      for (var column = 0; column < 2; column++) {
        final origin = Offset(25 + column * 540, 70 + row * 140);
        label(['Pressure ramp', 'Brush taper', 'Small loops', 'Reversals', 'Fountain pressure'][row], origin);
        canvas.save();
        canvas.translate(origin.dx, origin.dy + 10);
        StrokeSmoother.paint(canvas, canvasSize, points, row == 0 ? 12 : 4,
          const Color(0xff2947c7), penStyle: PenStyle(
            type: row == 4 ? PenType.fountain : PenType.brush,
            pressureSensitivity: row == 0 ? 1 : .5,
            tipSharpness: row == 0 ? 0 : .8, geometryVersion: column + 1));
        canvas.restore();
      }
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width.toInt(), height.toInt());
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final output = File('${Directory.systemTemp.path}/papertrail_ink_preview.png');
    await output.writeAsBytes(png!.buffer.asUint8List());
    debugPrint(output.path);
    image.dispose(); picture.dispose();
  });
}
