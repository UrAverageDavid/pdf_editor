/// Folder membership is separate from annotation saves so editing a document
/// cannot overwrite its location in the library.
class LibraryFolders {
  LibraryFolders({Map<String, String> folders = const {},
    Map<String, String> assignments = const {}})
      : folders = Map.unmodifiable(folders),
        assignments = Map.unmodifiable(assignments);

  final Map<String, String> folders;
  final Map<String, String> assignments;

  String? validateName(String name, {String? exceptId}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Enter a folder name.';
    if (trimmed.length > 80) return 'Use 80 characters or fewer.';
    if (folders.entries.any((entry) => entry.key != exceptId &&
        entry.value.toLowerCase() == trimmed.toLowerCase())) {
      return 'A folder with this name already exists.';
    }
    return null;
  }

  LibraryFolders rename(String id, String name) {
    final error = validateName(name, exceptId: id);
    if (error != null) throw ArgumentError(error);
    return LibraryFolders(folders: {...folders, id: name.trim()}, assignments: assignments);
  }

  LibraryFolders delete(String id) => LibraryFolders(
    folders: {...folders}..remove(id),
    assignments: {...assignments}..removeWhere((_, folder) => folder == id),
  );

  LibraryFolders move(String documentId, String? folderId) {
    if (folderId != null && !folders.containsKey(folderId)) {
      throw ArgumentError('This folder no longer exists.');
    }
    final updated = {...assignments}..remove(documentId);
    if (folderId != null) updated[documentId] = folderId;
    return LibraryFolders(folders: folders, assignments: updated);
  }

  Map<String, dynamic> toJson() => {
    'schema': 1, 'folders': folders, 'assignments': assignments,
  };

  factory LibraryFolders.fromJson(Map<String, dynamic> json) {
    if (json['schema'] != 1) throw const FormatException('Unsupported folder format');
    final folders = Map<String, String>.from(json['folders'] as Map<String, dynamic>);
    final assignments = Map<String, String>.from(json['assignments'] as Map<String, dynamic>);
    final result = LibraryFolders(folders: folders, assignments: assignments);
    for (final entry in folders.entries) {
      if (entry.key.isEmpty || entry.value != entry.value.trim() ||
          result.validateName(entry.value, exceptId: entry.key) != null) {
        throw const FormatException('Invalid folder');
      }
    }
    for (final entry in assignments.entries) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(entry.key) || !folders.containsKey(entry.value)) {
        throw const FormatException('Invalid folder assignment');
      }
    }
    return result;
  }
}
