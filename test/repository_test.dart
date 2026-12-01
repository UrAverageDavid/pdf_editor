import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/features/document/local_repository.dart';
import 'package:papertrail/features/document/app_document.dart';
import 'package:papertrail/features/document/library_folders.dart';
import 'package:papertrail/features/annotations/ink.dart';

import 'helpers.dart';

Future<List<File>> noteFiles(Directory directory) async {
  final files = await directory.list().where((entry) => entry is File &&
    RegExp(r'notes-[0-9]+\.json$').hasMatch(entry.path)).cast<File>().toList();
  return files..sort((a, b) => b.path.compareTo(a.path));
}

void main() {
  late Directory temp;
  late LocalRepository repository;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('papertrail-test-');
    repository = LocalRepository(Directory('${temp.path}/library'));
  });
  tearDown(() async { await temp.delete(recursive: true); });

  test('summaries persist, sort by recency and update after saving', () async {
    final first = sampleDocument();
    first.annotations[0] = [stroke('one')];
    final second = sampleDocument(id: List.filled(64, 'b').join());
    second.modifiedAt = first.modifiedAt.add(const Duration(days: 1));
    await repository.save(first.toJson());
    await repository.save(second.toJson());
    final reopened = LocalRepository(repository.root);
    final summaries = await reopened.recent();
    expect(summaries.map((entry) => entry.id), [second.id, first.id]);
    expect(summaries.last.toJson(), DocumentSummary.fromDocument(first).toJson());
    first.annotations[0]!.add(stroke('two'));
    first.modifiedAt = second.modifiedAt.add(const Duration(days: 1));
    await repository.save(first.toJson());
    expect((await reopened.recent()).first.toJson(), DocumentSummary.fromDocument(first).toJson());
  });

  test('missing, corrupt and stale summaries rebuild from committed notes', () async {
    final document = sampleDocument();
    await repository.save(document.toJson());
    final cache = File('${repository.root.path}/${document.id}/library-summary.json');
    await cache.delete(); // Existing library with no summary metadata.
    expect((await repository.recent()).single.strokeCount, 0);
    expect(await cache.exists(), isTrue);
    final oldSummary = await cache.readAsString();
    document.annotations[0] = [stroke('new')];
    await repository.save(document.toJson());
    await cache.writeAsString(oldSummary); // Crash after notes commit, before cache update.
    expect((await repository.recent()).single.strokeCount, 1);
    await cache.writeAsString('{broken');
    expect((await repository.recent()).single.strokeCount, 1);
    expect(jsonDecode(await cache.readAsString()), contains('sha256'));
  });

  test('warm library reads metadata; opening still validates the full notes', () async {
    final document = sampleDocument();
    document.annotations[0] = [stroke('one')];
    await repository.save(document.toJson());
    final directory = Directory('${repository.root.path}/${document.id}');
    final latest = (await noteFiles(directory)).first;
    final stat = await latest.stat();
    final bytes = await latest.readAsBytes();
    // Deliberately preserve the cache freshness markers while damaging content.
    // A summary is not an integrity certificate: only opening checks all bytes.
    bytes[0] = 32;
    await latest.writeAsBytes(bytes);
    await latest.setLastModified(stat.modified);
    expect((await repository.recent()).single.strokeCount, 1);
    await expectLater(repository.load(document.id), throwsFormatException);
  });

  test('changed or newer damaged notes invalidate the cache and retain recovery', () async {
    final document = sampleDocument();
    document.annotations[0] = [stroke('first')];
    await repository.save(document.toJson());
    document.annotations[0]!.add(stroke('second'));
    await repository.save(document.toJson());
    final directory = Directory('${repository.root.path}/${document.id}');
    final latest = (await noteFiles(directory)).first;
    await latest.writeAsString('{broken');
    expect((await repository.recent()).single.strokeCount, 1);
    final loaded = (await repository.load(document.id))!;
    expect(loaded.recovered, isTrue);
    expect(loaded.document.strokeCount, 1);
    final newer = File('${directory.path}/notes-99999999999999999999.json');
    await newer.writeAsString('{broken');
    expect((await repository.recent()).single.strokeCount, 1);
    expect(await latest.exists(), isTrue);
    expect(await newer.exists(), isTrue);
    for (final file in await noteFiles(directory)) {
      await file.writeAsString('{broken');
    }
    await expectLater(repository.recent(), throwsFormatException);
  });

  test('cache write failure does not fail a note save or hide the document', () async {
    final document = sampleDocument();
    final cachePath = '${repository.root.path}/${document.id}/library-summary.json';
    await Directory(cachePath).create(recursive: true); // Prevent cache replacement.
    await repository.save(document.toJson());
    expect((await repository.load(document.id))!.document.id, document.id);
    expect((await repository.recent()).single.id, document.id);
  });

  test('partial saves and removed notes do not create phantom library entries', () async {
    final document = sampleDocument();
    await repository.save(document.toJson());
    final directory = Directory('${repository.root.path}/${document.id}');
    await File('${directory.path}/notes-99999999999999999999.json.part').writeAsString('{');
    expect(await repository.recent(), hasLength(1));
    for (final file in await noteFiles(directory)) { await file.delete(); }
    expect(await repository.recent(), isEmpty);
  });

  test('existing libraries start without folders or assignments', () async {
    await repository.save(sampleDocument().toJson());
    final folders = await repository.loadFolders();
    expect(folders.folders, isEmpty);
    expect(folders.assignments, isEmpty);
    expect(await repository.recent(), hasLength(1));
  });

  test('folder moves and renames survive reopen and independent note saves', () async {
    final document = sampleDocument();
    await repository.save(document.toJson());
    var folders = LibraryFolders().rename('biology', ' Biology ')
      .rename('physics', 'Physics').move(document.id, 'biology');
    await repository.saveFolders(folders);
    final reopened = LocalRepository(repository.root);
    expect((await reopened.loadFolders()).assignments[document.id], 'biology');
    folders = folders.rename('biology', 'Life sciences').move(document.id, 'physics');
    await reopened.saveFolders(folders);
    document.annotations[0] = [stroke('new-note')];
    await repository.save(document.toJson());
    final loaded = await repository.loadFolders();
    expect(loaded.folders['biology'], 'Life sciences');
    expect(loaded.assignments[document.id], 'physics');
    expect((await repository.load(document.id))!.document.strokeCount, 1);
    await repository.saveFolders(loaded.delete('physics'));
    expect((await reopened.loadFolders()).assignments, isEmpty);
    expect((await reopened.recent()).single.strokeCount, 1);
  });

  test('moving to Unfiled persists without removing the folder', () async {
    final id = sampleDocument().id;
    final folders = LibraryFolders().rename('topic', 'Topic').move(id, 'topic');
    await repository.saveFolders(folders.move(id, null));
    final loaded = await repository.loadFolders();
    expect(loaded.assignments, isEmpty);
    expect(loaded.folders, {'topic': 'Topic'});
  });

  test('folder names reject blanks and duplicates and moves reject missing folders', () {
    final folders = LibraryFolders().rename('one', 'Biology');
    expect(() => folders.rename('two', ' biology '), throwsArgumentError);
    expect(() => folders.rename('two', '  '), throwsArgumentError);
    expect(() => folders.move(sampleDocument().id, 'missing'), throwsArgumentError);
  });

  test('partial folder writes are ignored and completed corruption is reported', () async {
    await repository.saveFolders(LibraryFolders().rename('one', 'Biology'));
    final directory = Directory('${repository.root.path}/folders');
    await File('${directory.path}/notes-99999999999999999999.json.part').writeAsString('{');
    expect((await repository.loadFolders()).folders, {'one': 'Biology'});
    await File('${directory.path}/notes-99999999999999999998.json').writeAsString('{');
    await expectLater(repository.loadFolders(), throwsFormatException);
  });

  test('imports identical bytes under one ID without modifying the source', () async {
    final source = File('${temp.path}/original.pdf');
    final bytes = await File('test/fixtures/document.pdf').readAsBytes();
    await source.writeAsBytes(bytes);
    final id = await repository.importPdf(XFile(source.path));
    final again = await repository.importPdf(XFile(source.path));
    expect(again, id);
    expect(await source.readAsBytes(), bytes);
    expect(await File(repository.pdfPath(id)).readAsBytes(), bytes);
    await repository.verifySource(id);
    await File(repository.pdfPath(id)).writeAsString('Externally modified PDF');
    await expectLater(repository.verifySource(id), throwsFormatException);
    expect(await source.readAsBytes(), bytes);
  });

  test('restores the correct document and recovers from corrupt newest generation', () async {
    final document = sampleDocument();
    document.annotations[0] = [stroke('first')];
    await repository.save(document.toJson());
    document.annotations[0]!.add(stroke('second'));
    await repository.save(document.toJson());
    expect((await repository.load(document.id))!.document.strokeCount, 2);
    final directory = Directory('${repository.root.path}/${document.id}');
    final files = await noteFiles(directory);
    await File(files.first.path).writeAsString('{corrupt');
    final recovered = await repository.load(document.id);
    expect(recovered!.recovered, isTrue);
    expect(recovered.document.strokeCount, 1);
    expect(await repository.load(List.filled(64, 'b').join()), isNull);
    expect(await File(files.first.path).exists(), isTrue);
  });

  test('a partial write cannot replace the last completed save', () async {
    final document = sampleDocument();
    document.annotations[0] = [stroke('saved')];
    await repository.save(document.toJson());
    await File('${repository.root.path}/${document.id}/notes-99999999999999999999.json.part')
      .writeAsString('incomplete');
    expect((await repository.load(document.id))!.document.annotations[0]!.single.id, 'saved');
  });

  test('writing area and ink reopen from disk without altering the PDF', () async {
    final source = File('test/fixtures/document.pdf');
    final bytes = await source.readAsBytes();
    final id = await repository.importPdf(XFile(source.path));
    final document = sampleDocument(id: id);
    document.writingAreas[1] = const WritingArea(width: 1.5, visible: false);
    document.annotations[1] = [InkStroke(id: 'note', pageIndex: 1,
      surface: InkSurface.notes, points: const [InkPoint(1.2, .5, .7, 0)],
      width: 2, color: 0xff000000, createdAt: DateTime.utc(2026))];
    await repository.save(document.toJson());
    final loaded = (await repository.load(id))!.document;
    expect(loaded.toJson(), document.toJson());
    expect(await File(repository.pdfPath(id)).readAsBytes(), bytes);
    expect(await source.readAsBytes(), bytes);
  });

  test('retains a bounded number of successful generations', () async {
    final document = sampleDocument();
    for (var i = 0; i < 8; i++) { await repository.save(document.toJson()); }
    final files = await noteFiles(Directory('${repository.root.path}/${document.id}'));
    expect(files, hasLength(3));
  });
}
