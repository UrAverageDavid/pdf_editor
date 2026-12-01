import 'package:flutter/material.dart';

import '../features/document/app_document.dart';
import '../features/document/library_folders.dart';

class FolderControls extends StatelessWidget {
  const FolderControls({super.key, required this.folders, required this.documents,
    required this.selectedFolder, required this.onSelect, required this.onChanged});

  final LibraryFolders folders;
  final List<DocumentSummary> documents;
  // null shows all documents; the empty string shows unfiled documents.
  final String? selectedFolder;
  final ValueChanged<String?> onSelect;
  final ValueChanged<LibraryFolders> onChanged;

  Future<void> _nameFolder(BuildContext context, [String? id]) async {
    final name = await showDialog<String>(context: context,
      builder: (_) => _FolderNameDialog(folders: folders, folderId: id));
    if (name == null) return;
    final folderId = id ?? 'folder-${DateTime.now().microsecondsSinceEpoch}';
    onChanged(folders.rename(folderId, name));
  }

  Future<void> _deleteFolder(BuildContext context, String id) async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Delete folder?'),
      content: Text('Delete “${folders.folders[id]}”? Its documents and notes will be kept in Unfiled.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete folder')),
      ],
    ));
    if (confirmed == true) onChanged(folders.delete(id));
  }

  @override
  Widget build(BuildContext context) {
    final entries = folders.folders.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Expanded(child: Text('Folders', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600))),
        TextButton.icon(onPressed: () => _nameFolder(context),
          icon: const Icon(Icons.create_new_folder_outlined, size: 20), label: const Text('New folder')),
      ]),
      const SizedBox(height: 10),
      Wrap(spacing: 10, runSpacing: 10, children: [
        ChoiceChip(label: Text('All documents (${documents.length})'), selected: selectedFolder == null,
          onSelected: (_) => onSelect(null)),
        ChoiceChip(label: Text('Unfiled (${documents.where((d) => !folders.assignments.containsKey(d.id)).length})'),
          selected: selectedFolder == '', onSelected: (_) => onSelect('')),
      ]),
      const SizedBox(height: 16),
      if (entries.isEmpty)
        const Padding(padding: EdgeInsets.only(bottom: 8), child: Text(
          'Create a folder for a subject, project, or topic.',
          style: TextStyle(color: Color(0xff777e75)))),
      LayoutBuilder(builder: (context, constraints) => Wrap(spacing: 12, runSpacing: 12,
        children: entries.map((entry) {
          final selected = selectedFolder == entry.key;
          final count = documents.where((d) => folders.assignments[d.id] == entry.key).length;
          return SizedBox(width: constraints.maxWidth < 240 ? constraints.maxWidth : 240,
            child: Material(color: selected ? const Color(0xffedf0fb) : Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: selected ? const Color(0xff2947c7) : const Color(0xffdddfd7))),
              clipBehavior: Clip.antiAlias,
              child: ListTile(selected: selected, onTap: () => onSelect(entry.key),
                leading: Icon(selected ? Icons.folder_open_outlined : Icons.folder_outlined),
                title: Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('$count ${count == 1 ? 'document' : 'documents'}'),
                trailing: PopupMenuButton<String>(tooltip: 'Options for ${entry.value}',
                  onSelected: (action) {
                    if (action == 'rename') { _nameFolder(context, entry.key); }
                    else { _deleteFolder(context, entry.key); }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('Rename folder')),
                    PopupMenuItem(value: 'delete', child: Text('Delete folder')),
                  ]),
              ),
            ));
        }).toList())),
      const SizedBox(height: 28),
    ]);
  }
}

Future<void> moveDocumentToFolder(BuildContext context, DocumentSummary document,
    LibraryFolders folders, ValueChanged<LibraryFolders> onChanged) async {
  final entries = folders.folders.entries.toList()
    ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
  final selected = await showDialog<String>(context: context, builder: (context) => SimpleDialog(
    title: Text('Move “${document.displayName}”'),
    children: [
      for (final entry in [const MapEntry('', 'Unfiled'), ...entries])
        SimpleDialogOption(onPressed: () => Navigator.pop(context, entry.key),
          child: Row(children: [
            Icon((folders.assignments[document.id] ?? '') == entry.key
              ? Icons.check_circle_outline : Icons.folder_outlined, size: 20),
            const SizedBox(width: 12), Expanded(child: Text(entry.value)),
          ])),
      SimpleDialogOption(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
    ],
  ));
  if (selected != null) onChanged(folders.move(document.id, selected.isEmpty ? null : selected));
}

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({required this.folders, this.folderId});
  final LibraryFolders folders;
  final String? folderId;
  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  final _form = GlobalKey<FormState>();
  late final _controller = TextEditingController(text: widget.folders.folders[widget.folderId] ?? '');

  void _submit() {
    if (_form.currentState!.validate()) Navigator.pop(context, _controller.text.trim());
  }

  @override
  void dispose() { _controller.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.folderId == null ? 'New folder' : 'Rename folder'),
    content: Form(key: _form, child: TextFormField(controller: _controller, autofocus: true,
      maxLength: 80, textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(labelText: 'Folder name', hintText: 'e.g. Biology'),
      validator: (value) => widget.folders.validateName(value ?? '', exceptId: widget.folderId),
      onFieldSubmitted: (_) => _submit())),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _submit, child: Text(widget.folderId == null ? 'Create folder' : 'Save')),
    ],
  );
}
