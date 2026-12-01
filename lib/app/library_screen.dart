import 'package:flutter/material.dart';

import '../features/document/app_document.dart';
import '../features/document/library_folders.dart';
import 'app.dart';
import 'folder_controls.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key, required this.documents, required this.loading,
    required this.error, required this.onOpen,
    required this.onRecent, required this.onRetry, required this.folders,
    required this.selectedFolder, required this.onSelectFolder, required this.onFoldersChanged});
  final List<DocumentSummary> documents;
  final bool loading;
  final String? error;
  final VoidCallback onOpen;
  final void Function(DocumentSummary) onRecent;
  final VoidCallback onRetry;
  final LibraryFolders folders;
  final String? selectedFolder;
  final ValueChanged<String?> onSelectFolder;
  final ValueChanged<LibraryFolders> onFoldersChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final wide = constraints.maxWidth >= 850;
    final visibleDocuments = documents.where((document) => selectedFolder == null ||
      (folders.assignments[document.id] ?? '') == selectedFolder).toList();
    final heading = selectedFolder == null ? 'Recent documents' :
      selectedFolder == '' ? 'Unfiled' : folders.folders[selectedFolder] ?? 'Recent documents';
    return Row(children: [
      if (wide) Container(width: 232, decoration: const BoxDecoration(color: Color(0xffeeefe8),
        border: Border(right: BorderSide(color: Color(0xffdddfd7)))),
        padding: const EdgeInsets.fromLTRB(24, 30, 24, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Brand(), const SizedBox(height: 54),
          Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: .65), borderRadius: BorderRadius.circular(10)),
            child: const Row(children: [Icon(Icons.auto_stories_outlined, size: 20),
              SizedBox(width: 12), Expanded(child: Text('My documents', style: TextStyle(fontWeight: FontWeight.w600)))])),
        ])),
      Expanded(child: CustomScrollView(slivers: [
        SliverPadding(padding: EdgeInsets.fromLTRB(wide ? 56 : 24, 32, wide ? 56 : 24, 0),
          sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!wide) ...[const Brand(), const SizedBox(height: 38)],
            FilledButton.icon(onPressed: onOpen, icon: const Icon(Icons.add, size: 20),
              label: const Text('Open a PDF')),
            const SizedBox(height: 24),
            const Divider(), const SizedBox(height: 26),
            if (!loading && error == null) FolderControls(folders: folders, documents: documents,
              selectedFolder: selectedFolder, onSelect: onSelectFolder, onChanged: onFoldersChanged),
            Row(children: [Expanded(child: Text(heading, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600))),
              Text('${visibleDocuments.length} ${visibleDocuments.length == 1 ? 'document' : 'documents'}',
                style: const TextStyle(fontSize: 12, color: Color(0xff777e75)))]),
            const SizedBox(height: 18),
            if (loading) const LinearProgressIndicator(),
            if (error != null) Container(padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: const Color(0xfffff0dc), borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('The document library needs attention.'), const SizedBox(height: 8),
                SelectableText(error!), TextButton(onPressed: onRetry, child: const Text('Try again')),
              ])),
            if (!loading && error == null && visibleDocuments.isEmpty) Container(
              width: double.infinity, padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(border: Border.all(color: const Color(0xffdddfd7)),
                borderRadius: BorderRadius.circular(14)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.note_add_outlined, color: Color(0xff8a9383)), const SizedBox(height: 16),
                const Text('No documents here yet.',
                  style: const TextStyle(fontSize: 16)), const SizedBox(height: 8),
                Text(selectedFolder == null
                  ? 'Open a PDF to get started.'
                  : 'Open a new PDF here, or move documents using their folder menu in All documents.',
                  style: const TextStyle(height: 1.6, color: Color(0xff777e75))),
              ])),
          ]))),
        SliverPadding(padding: EdgeInsets.fromLTRB(wide ? 56 : 24, 0, wide ? 56 : 24, 40),
          sliver: SliverList.builder(itemCount: visibleDocuments.length, itemBuilder: (context, index) {
            final document = visibleDocuments[index];
            final date = document.modifiedAt.toLocal();
            return Padding(padding: const EdgeInsets.only(bottom: 10), child: Material(
              color: Colors.white, shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xffe3e5dc))),
              child: ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                onTap: () => onRecent(document),
                leading: Container(width: 44, height: 52, decoration: BoxDecoration(
                  color: const Color(0xffedf0fb), borderRadius: BorderRadius.circular(7)),
                  child: const Icon(Icons.description_outlined, color: accent)),
                title: Text(document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                subtitle: Padding(padding: const EdgeInsets.only(top: 7), child: Text(
                  '${document.pageCount} pages  ·  ${document.strokeCount} strokes  ·  ${date.month}/${date.day}/${date.year}',
                  style: const TextStyle(fontSize: 12, color: Color(0xff777e75)))),
                trailing: IconButton(tooltip: 'Move ${document.displayName} to folder',
                  onPressed: loading || error != null ? null :
                    () => moveDocumentToFolder(context, document, folders, onFoldersChanged),
                  icon: const Icon(Icons.drive_file_move_outlined, size: 22)),
              ),
            ));
          })),
      ])),
    ]);
  });
}

class Brand extends StatelessWidget {
  const Brand({super.key});
  @override
  Widget build(BuildContext context) => const Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(Icons.edit_note_rounded, color: accent, size: 31), SizedBox(width: 9),
    Flexible(child: Text('papertrail', maxLines: 1, overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 22, letterSpacing: -.8, fontWeight: FontWeight.w600))),
  ]);
}
