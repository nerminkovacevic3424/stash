import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/backup.dart';
import '../data/store.dart';
import 'theme.dart';

/// Save the whole library to a file, and load one back. Moves a library to a
/// new phone, or between the phone and the web app.
class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key, required this.store});
  final Store store;

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  bool _busy = false;

  Store get store => widget.store;

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (e) {
      if (mounted) _say(e is BackupFormatException ? e.message : 'Something went wrong: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() => _run(() async {
    final json = await exportLibrary(store.repo);
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final saved = await FilePicker.saveFile(
      dialogTitle: 'Save your Swoopsy backup',
      fileName: 'stash-backup-${d.year}-${two(d.month)}-${two(d.day)}.json',
      bytes: Uint8List.fromList(utf8.encode(json)),
      mimeType: 'application/json',
    );
    if (saved != null && mounted) _say('Backup saved with ${store.total} posts');
  });

  Future<void> _import() => _run(() async {
    final file = await FilePicker.pickFile(dialogTitle: 'Choose a Swoopsy backup');
    if (file == null) return;
    final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    final r = await importLibrary(store.repo, text);
    await store.reload();
    store.background();
    if (!mounted) return;
    String n(int count, String word) => '$count $word${count == 1 ? '' : 's'}';
    _say(
      r.posts == 0 && r.folders == 0
          ? 'Nothing new: everything in this backup is already here'
          : 'Added ${n(r.posts, 'post')} and ${n(r.folders, 'folder')}'
                '${r.skipped > 0 ? '. ${n(r.skipped, 'post')} you already had were skipped' : ''}',
    );
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget card({required IconData icon, required String title, required String body, required Widget button}) =>
        Material(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, size: 22, color: scheme.onPrimaryContainer),
                ),
                const SizedBox(height: 14),
                Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(body, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                button,
              ],
            ),
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Backup and restore')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          card(
            icon: Icons.save_alt_rounded,
            title: 'Save a backup',
            body:
                'Saves all ${store.folders.length} folders and ${store.total} posts, with your notes, '
                'favorites and tags, to one file you can keep anywhere.',
            button: FilledButton.icon(style: fullWidthButton, 
              onPressed: _busy ? null : _export,
              icon: const Icon(Icons.download_rounded),
              label: const Text('Save backup file'),
            ),
          ),
          const SizedBox(height: 16),
          card(
            icon: Icons.restore_rounded,
            title: 'Restore from a backup',
            body:
                'Adds the folders and posts from a backup file to this library. Nothing here is '
                'removed or replaced, and posts you already have are skipped.',
            button: FilledButton.tonalIcon(style: fullWidthButton, 
              onPressed: _busy ? null : _import,
              icon: const Icon(Icons.upload_file_rounded),
              label: const Text('Choose backup file'),
            ),
          ),
          if (_busy) ...[const SizedBox(height: 24), const Center(child: CircularProgressIndicator())],
        ],
      ),
    );
  }
}
