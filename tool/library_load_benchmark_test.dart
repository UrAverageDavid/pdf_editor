import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/features/annotations/ink.dart';
import 'package:papertrail/features/document/app_document.dart';
import 'package:papertrail/features/document/local_repository.dart';

void main() {
  test('compare full-document library loads with persisted summaries', () async {
    final temp = await Directory.systemTemp.createTemp('papertrail-library-benchmark-');
    addTearDown(() => temp.delete(recursive: true));
    final repository = LocalRepository(temp);
    final ids = <String>[];
    final strokes = List.generate(200, (index) => InkStroke(id: 'stroke-$index',
      pageIndex: index % 3, width: 2, color: 0xff000000, createdAt: DateTime.utc(2026),
      points: List.generate(64, (point) => InkPoint(point / 64, .5, .5, point))));
    for (final count in [10, 50, 100]) {
      for (var index = ids.length; index < count; index++) {
        final id = index.toRadixString(16).padLeft(64, '0');
        ids.add(id);
        final document = AppDocument(id: id, displayName: 'Document $index.pdf',
          sourcePath: '', originalPath: '', pageCount: 3,
          modifiedAt: DateTime.utc(2026).add(Duration(minutes: index)),
          annotations: {for (var page = 0; page < 3; page++)
            page: strokes.where((stroke) => stroke.pageIndex == page).toList()});
        await repository.save(document.toJson());
      }
      final full = Stopwatch()..start();
      final documents = <AppDocument>[];
      for (final id in ids) { documents.add((await repository.load(id))!.document); }
      full.stop();
      final cached = Stopwatch()..start();
      final summaries = await repository.recent();
      cached.stop();
      expect(summaries, hasLength(count));
      expect(summaries.every((entry) => entry.strokeCount == 200), isTrue);
      expect(documents.fold<int>(0, (total, doc) => total + doc.strokeCount), count * 200);
      debugPrint('$count documents / ${count * 12800} points: '
        'full load ${full.elapsedMilliseconds} ms; '
        'summaries ${cached.elapsedMilliseconds} ms');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
