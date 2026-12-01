import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;

import 'app_document.dart';
import 'library_folders.dart';

/// Owns imported PDF snapshots and append-only generations of annotation JSON.
/// A generation is flushed and renamed before older generations are collected.
class LocalRepository implements AnnotationRepository {
  LocalRepository(this.root);
  final Directory root;

  String pdfPath(String id) => p.join(root.path, id, 'source.pdf');

  Future<LibraryFolders> loadFolders() async {
    final directory = Directory(p.join(root.path, 'folders'));
    if (!await directory.exists()) return LibraryFolders();
    final generations = await _generations(directory);
    // Surface damage instead of silently reverting a move or folder deletion.
    if (generations.isEmpty) return LibraryFolders();
    return LibraryFolders.fromJson(await Isolate.run(() => _readEnvelope(generations.first.path)));
  }

  Future<void> saveFolders(LibraryFolders folders) async {
    final directory = p.join(root.path, 'folders');
    final snapshot = folders.toJson();
    LibraryFolders.fromJson(snapshot);
    await Isolate.run(() => _writeSnapshot(directory, snapshot, (data) {
      LibraryFolders.fromJson(data);
    }));
  }

  Future<String> importPdf(XFile picked) async {
    await root.create(recursive: true);
    final temporary = File(p.join(root.path,
        'import-${DateTime.now().microsecondsSinceEpoch}.part'));
    try {
      final sink = temporary.openWrite();
      try {
        await sink.addStream(picked.openRead());
        await sink.flush();
      } finally { await sink.close(); }
      final id = await fingerprint(temporary.path);
      final destination = File(pdfPath(id));
      await destination.parent.create(recursive: true);
      if (!await destination.exists()) {
        await temporary.rename(destination.path);
      } else if (await fingerprint(destination.path) != id) {
        throw const FormatException('The stored PDF has changed. Notes were not opened.');
      }
      return id;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<void> verifySource(String id) async {
    if (await fingerprint(pdfPath(id)) != id) {
      throw const FormatException('The stored PDF changed. Existing notes were preserved.');
    }
  }

  @override
  Future<DocumentLoad?> load(String id) {
    final rootPath = root.path;
    return Isolate.run(() => _loadDocument(rootPath, id));
  }

  @override
  Future<void> save(Map<String, dynamic> snapshot) async {
    final rootPath = root.path;
    await Isolate.run(() => _writeGeneration(rootPath, snapshot));
  }

  @override
  Future<List<DocumentSummary>> recent() {
    final rootPath = root.path;
    // Migration and cache repair can decode notes. Keep that work, as well as
    // directory traversal, off the UI isolate and return metadata only.
    return Isolate.run(() => _readLibrary(rootPath));
  }
}

Future<DocumentLoad?> _loadDocument(String root, String id, [List<File>? files]) async {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) throw ArgumentError('Invalid document ID');
  final directory = Directory(p.join(root, id));
  if (!await directory.exists()) return null;
  final generations = files ?? await _generations(directory);
  var recovered = false;
  for (final file in generations) {
    try {
      final document = AppDocument.fromJson(_readEnvelope(file.path),
        p.join(directory.path, 'source.pdf'));
      if (document.id != id) throw const FormatException('Document identity mismatch');
      return DocumentLoad(document, recovered: recovered);
    } on FormatException { recovered = true;
    } on TypeError { recovered = true;
    } on RangeError { recovered = true; }
  }
  if (generations.isNotEmpty) {
    throw const FormatException('Saved notes could not be read. The files were preserved.');
  }
  return null;
}

Future<List<DocumentSummary>> _readLibrary(String root) async {
  final directory = Directory(root);
  if (!await directory.exists()) return [];
  final documents = <DocumentSummary>[];
  await for (final entity in directory.list()) {
    final id = p.basename(entity.path);
    if (entity is! Directory || !RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) continue;
    final generations = await _generations(entity);
    if (generations.isEmpty) continue;
    final latest = generations.first;
    final stat = await latest.stat();
    final cache = File(p.join(entity.path, 'library-summary.json'));
    try {
      final data = _readEnvelope(cache.path);
      final summary = DocumentSummary.fromJson(data['document'] as Map<String, dynamic>);
      if (data['schema'] == 1 && summary.id == id &&
          data['generation'] == p.basename(latest.path) &&
          data['length'] == stat.size &&
          data['modified'] == stat.modified.microsecondsSinceEpoch) {
        documents.add(summary);
        continue;
      }
    } on FormatException { // A cache is disposable; notes remain authoritative.
    } on TypeError {
    } on RangeError {
    } on FileSystemException { }
    final loaded = await _loadDocument(root, id, generations);
    if (loaded == null) continue;
    final summary = DocumentSummary.fromDocument(loaded.document);
    documents.add(summary);
    // Never certify a damaged generation using metadata from its predecessor.
    if (!loaded.recovered) await _cacheSummary(latest, stat, summary);
  }
  documents.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
  return documents;
}

Future<void> _cacheSummary(File generation, FileStat stat, DocumentSummary summary) async {
  final cache = File(p.join(generation.parent.path, 'library-summary.json'));
  final temp = File('${cache.path}-${DateTime.now().microsecondsSinceEpoch}.part');
  try {
    final payload = jsonEncode({'schema': 1, 'generation': p.basename(generation.path),
      'length': stat.size, 'modified': stat.modified.microsecondsSinceEpoch,
      'document': summary.toJson()});
    await temp.writeAsString(jsonEncode({
      'sha256': sha256.convert(utf8.encode(payload)).toString(), 'payload': payload,
    }), flush: true);
    // Windows cannot rename over an existing file. A missing cache after a
    // crash is harmless: the next library read rebuilds it from committed notes.
    if (await cache.exists()) await cache.delete();
    await temp.rename(cache.path);
  } on FileSystemException {
    // Cache failures must not turn a committed note save into a failed save.
  } finally {
    try { if (await temp.exists()) await temp.delete(); } on FileSystemException { }
  }
}

Future<String> fingerprint(String path) => Isolate.run(() async =>
    (await sha256.bind(File(path).openRead()).first).toString());

Future<List<File>> _generations(Directory directory) async {
  final files = await directory.list().where((f) => f is File &&
      RegExp(r'^notes-[0-9]+\.json$').hasMatch(p.basename(f.path))).cast<File>().toList();
  files.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
  return files;
}

Map<String, dynamic> _readEnvelope(String path) {
  final envelope = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  final payload = envelope['payload'] as String;
  if (sha256.convert(utf8.encode(payload)).toString() != envelope['sha256']) {
    throw const FormatException('Note checksum mismatch');
  }
  return jsonDecode(payload) as Map<String, dynamic>;
}

Future<void> _writeGeneration(String root, Map<String, dynamic> snapshot) async {
  final id = snapshot['id'] as String;
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) throw ArgumentError('Invalid document ID');
  final generation = await _writeSnapshot(p.join(root, id), snapshot, (data) {
    if (AppDocument.fromJson(data, '').id != id) {
      throw const FormatException('Document identity mismatch');
    }
  });
  final summary = DocumentSummary.fromJson({
    ...snapshot, 'strokeCount': (snapshot['strokes'] as List<dynamic>).length,
  });
  await _cacheSummary(generation, await generation.stat(), summary);
}

Future<File> _writeSnapshot(String path, Map<String, dynamic> snapshot,
    void Function(Map<String, dynamic>) validate) async {
  final directory = Directory(path);
  await directory.create(recursive: true);
  final previous = await _generations(directory);
  final now = DateTime.now().microsecondsSinceEpoch;
  final last = previous.isEmpty ? 0 : int.parse(
      p.basenameWithoutExtension(previous.first.path).substring(6));
  final generation = (now > last ? now : last + 1).toString().padLeft(20, '0');
  final output = File(p.join(directory.path, 'notes-$generation.json'));
  final temp = File('${output.path}.part');
  final payload = jsonEncode(snapshot);
  try {
    await temp.writeAsString(jsonEncode({
      'sha256': sha256.convert(utf8.encode(payload)).toString(), 'payload': payload,
    }), flush: true);
    // Unique destination: no delete/replace window and portable to Windows.
    await temp.rename(output.path);
  } finally {
    if (await temp.exists()) await temp.delete();
  }
  // Keep the new generation and two *valid* predecessors. Preserve corrupt
  // files for recovery/inspection; never collect the only usable backup.
  var kept = 0;
  for (final file in previous) {
    try {
      validate(_readEnvelope(file.path));
      if (++kept > 2) await file.delete();
    } on FormatException { continue;
    } on TypeError { continue;
    } on RangeError { continue;
    } on FileSystemException { continue; }
  }
  return output;
}
