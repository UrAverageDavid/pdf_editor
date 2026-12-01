import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papertrail/app/app.dart';
import 'package:papertrail/features/document/app_document.dart';
import 'package:papertrail/features/document/library_folders.dart';
import 'package:papertrail/features/document/local_repository.dart';
import 'package:papertrail/features/pdf_viewer/pdf_engine.dart';

import 'helpers.dart';

class _LibraryRepository extends LocalRepository {
  _LibraryRepository() : super(Directory('/unused'));
  LibraryFolders folders = LibraryFolders();
  bool failSave = false;
  final documents = [sampleDocument()];
  @override
  Future<List<DocumentSummary>> recent() async => documents.map(DocumentSummary.fromDocument).toList();
  @override
  Future<LibraryFolders> loadFolders() async => folders;
  @override
  Future<void> saveFolders(LibraryFolders value) async {
    if (failSave) throw const FileSystemException('Disk full');
    folders = value;
  }
}

class _UnusedEngine implements PdfEngine {
  @override
  Future<PdfDocumentHandle> open(String path) => throw UnimplementedError();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _start(WidgetTester tester, _LibraryRepository repository, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(PapertrailApp(repository: repository, engine: _UnusedEngine()));
  await tester.pumpAndSettle();
}

void main() {
  for (final width in [390.0, 1100.0]) {
    testWidgets('create, move, filter, rename and delete folders at width $width', (tester) async {
      final repository = _LibraryRepository();
      await _start(tester, repository, Size(width, 1000));
      await _tap(tester, find.text('New folder'));
      await tester.enterText(find.byType(TextFormField), 'Biology');
      await _tap(tester, find.text('Create folder'));
      expect(repository.folders.folders.values, ['Biology']);

      await _tap(tester, find.byTooltip('Move Test.pdf to folder'));
      await _tap(tester, find.descendant(of: find.byType(SimpleDialog), matching: find.text('Biology')));
      expect(repository.folders.assignments.values.single, repository.folders.folders.keys.single);
      await _tap(tester, find.text('Unfiled (0)'));
      expect(find.text('Test.pdf'), findsNothing);
      expect(find.text('No documents here yet.'), findsOneWidget);
      await _tap(tester, find.text('Biology'));
      expect(find.text('Test.pdf'), findsOneWidget);

      await _tap(tester, find.byTooltip('Options for Biology'));
      await _tap(tester, find.text('Rename folder'));
      await tester.enterText(find.byType(TextFormField), 'Life sciences');
      await _tap(tester, find.text('Save'));
      expect(repository.folders.folders.values, ['Life sciences']);
      expect(repository.folders.assignments, hasLength(1));

      await _tap(tester, find.byTooltip('Options for Life sciences'));
      await _tap(tester, find.text('Delete folder'));
      await _tap(tester, find.widgetWithText(FilledButton, 'Delete folder'));
      expect(repository.folders.folders, isEmpty);
      expect(repository.folders.assignments, isEmpty);
      expect(find.text('Test.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invalid names, cancellation and failed saves keep existing organization', (tester) async {
    final repository = _LibraryRepository();
    repository.folders = LibraryFolders().rename('one', 'Biology');
    await _start(tester, repository, const Size(1100, 1000));
    await _tap(tester, find.text('New folder'));
    await _tap(tester, find.text('Create folder'));
    expect(find.text('Enter a folder name.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), ' biology ');
    await _tap(tester, find.text('Create folder'));
    expect(find.text('A folder with this name already exists.'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(repository.folders.folders, hasLength(1));

    repository.failSave = true;
    await _tap(tester, find.byTooltip('Move Test.pdf to folder'));
    await _tap(tester, find.descendant(of: find.byType(SimpleDialog), matching: find.text('Biology')));
    expect(repository.folders.assignments, isEmpty);
    expect(find.textContaining('Could not save folders.'), findsOneWidget);
    expect(find.text('Unfiled (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
