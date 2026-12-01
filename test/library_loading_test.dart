import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/app/app.dart';
import 'package:papertrail/app/editor_screen.dart';
import 'package:papertrail/app/library_screen.dart';
import 'package:papertrail/features/document/app_document.dart';
import 'package:papertrail/features/document/library_folders.dart';
import 'package:papertrail/features/document/local_repository.dart';
import 'package:papertrail/features/pdf_viewer/pdf_engine.dart';

import 'helpers.dart';

class _Repository extends LocalRepository {
  _Repository() : super(Directory('/unused'));
  final document = sampleDocument();
  final other = sampleDocument(id: List.filled(64, 'b').join())
    ..modifiedAt = DateTime.utc(2026, 2);
  int scans = 0;
  int loads = 0;
  int folderLoads = 0;
  bool failSave = false;
  Map<String, dynamic>? saved;

  @override
  Future<List<DocumentSummary>> recent() async {
    scans++;
    return [other, document].map(DocumentSummary.fromDocument).toList();
  }

  @override
  Future<LibraryFolders> loadFolders() async {
    folderLoads++;
    return LibraryFolders().rename('topic', 'Biology').move(document.id, 'topic');
  }

  @override
  Future<DocumentLoad?> load(String id) async {
    loads++;
    return DocumentLoad(AppDocument.fromJson(document.toJson(), document.sourcePath));
  }

  @override
  Future<void> verifySource(String id) async {}

  @override
  Future<void> save(Map<String, dynamic> snapshot) async {
    if (failSave) throw const FileSystemException('Disk full');
    saved = snapshot;
  }
}

class _Engine implements PdfEngine {
  @override
  Future<PdfDocumentHandle> open(String path) async => _Pdf();
}

class _Pdf implements PdfDocumentHandle {
  @override
  int get pageCount => 3;
  @override
  List<Size> get pageSizes => List.filled(pageCount, const Size(612, 792));
  @override
  Future<ui.Image> renderPage({required int pageIndex, required double scale}) async {
    final picture = ui.PictureRecorder();
    Canvas(picture).drawColor(Colors.white, BlendMode.src);
    final recorded = picture.endRecording();
    try { return recorded.toImageSync(8, 8); }
    finally { recorded.dispose(); }
  }
  @override
  Future<ui.Image> renderTile({required int pageIndex, required Rect normalizedRegion,
    required double scale}) => renderPage(pageIndex: pageIndex, scale: scale);
  @override
  Future<void> close() async {}
}

void main() {
  for (final failSave in [false, true]) {
    testWidgets('return from editor updates only its summary (save fails: $failSave)', (tester) async {
      tester.view.physicalSize = const Size(1100, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _Repository();
      await tester.pumpWidget(PapertrailApp(repository: repository, engine: _Engine()));
      await tester.pumpAndSettle();
      expect(repository.scans, 1);
      expect(repository.loads, 0);
      final initial = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
      expect(initial.documents.first.id, repository.other.id);
      initial.onRecent(initial.documents.last);
      await tester.pumpAndSettle();
      expect(repository.loads, 1);
      final editor = tester.widget<EditorScreen>(find.byType(EditorScreen)).editor;
      editor.document.annotations[0] = [stroke('new-ink')];
      editor.markDirty();
      repository.failSave = failSave;
      await tester.tap(find.byTooltip('Back to documents'));
      await tester.pumpAndSettle();
      if (failSave) {
        expect(find.byType(EditorScreen), findsOneWidget);
        expect(find.textContaining('Could not save.'), findsOneWidget);
        repository.failSave = false;
        await tester.tap(find.byTooltip('Back to documents'));
        await tester.pumpAndSettle();
      }
      final library = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
      expect(library.documents, hasLength(2));
      expect(library.documents.first.id, repository.document.id);
      expect(library.documents.first.strokeCount, 1);
      expect(library.documents.first.modifiedAt, editor.document.modifiedAt);
      expect(library.folders.assignments[repository.document.id], 'topic');
      expect(repository.saved!['strokes'], hasLength(1));
      expect(repository.scans, 1, reason: 'Returning must not scan the library again');
      expect(repository.folderLoads, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
