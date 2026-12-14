import 'dart:convert';

import '../models.dart';
import 'repo.dart';

/// Marks a Swoopsy backup file, so any other JSON is refused politely.
const backupKind = 'stash-backup';
const backupVersion = 1;

/// What a restore added.
class RestoreResult {
  const RestoreResult({required this.folders, required this.posts, required this.skipped});
  final int folders;
  final int posts;

  /// Posts that were already saved here and were left as they are.
  final int skipped;
}

class BackupFormatException implements Exception {
  const BackupFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The whole library (folders and posts, with notes, tags and flags) as JSON.
/// Learned folder rules and settings are not included: they belong to this
/// device and are learned again quickly.
Future<String> exportLibrary(Repo repo) async {
  final folders = await repo.db.query('folders', where: 'deleted = 0', orderBy: 'sort_order, created_at');
  final posts = await repo.db.query('posts', where: 'deleted = 0', orderBy: 'created_at');
  return const JsonEncoder.withIndent(' ').convert({
    'kind': backupKind,
    'version': backupVersion,
    'exported_at': DateTime.now().toUtc().toIso8601String(),
    'folders': [for (final f in folders) _withoutSyncFields(f)],
    'posts': [for (final p in posts) _withoutSyncFields(p)],
  });
}

Map<String, Object?> _withoutSyncFields(Map<String, Object?> row) => {
  for (final e in row.entries)
    if (e.key != 'dirty' && e.key != 'deleted') e.key: e.value,
};

/// Adds a backup's folders and posts to this library. Nothing here is
/// replaced or removed: a folder with the same name is reused, and a post
/// whose link is already saved is skipped.
Future<RestoreResult> importLibrary(Repo repo, String text) async {
  final Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    throw const BackupFormatException('This file is not a Swoopsy backup.');
  }
  if (data is! Map || data['kind'] != backupKind) {
    throw const BackupFormatException('This file is not a Swoopsy backup.');
  }
  if ((data['version'] as int? ?? 0) > backupVersion) {
    throw const BackupFormatException('This backup was made by a newer version of Swoopsy. Update the app first.');
  }
  final folders = [
    for (final f in data['folders'] as List? ?? const [])
      if (f is Map) f.cast<String, Object?>(),
  ];
  final posts = [
    for (final p in data['posts'] as List? ?? const [])
      if (p is Map) p.cast<String, Object?>(),
  ];

  final db = repo.db;
  Future<Set<String>> columns(String table) async => {
    for (final c in await db.rawQuery('PRAGMA table_info($table)')) c['name'] as String,
  };
  final folderCols = await columns('folders');
  final postCols = await columns('posts');
  final now = DateTime.now().millisecondsSinceEpoch;

  var addedFolders = 0;
  var addedPosts = 0;
  var skipped = 0;

  await db.transaction((t) async {
    // Imported folder id -> folder id in this library.
    final folderMap = <String, String>{unsortedId: unsortedId};
    final existing = await t.query('folders', columns: ['id', 'name'], where: 'deleted = 0');
    final byName = {for (final f in existing) (f['name'] as String).toLowerCase(): f['id'] as String};
    final allIds = {
      for (final r in await t.query('folders', columns: ['id'])) r['id'] as String,
    };
    var order = (await t.rawQuery('SELECT COALESCE(MAX(sort_order), 0) AS n FROM folders')).first['n'] as int;

    for (final f in folders) {
      final id = f['id'] as String?;
      final name = (f['name'] as String?)?.trim();
      if (id == null || name == null || name.isEmpty || id == unsortedId) continue;
      final same = byName[name.toLowerCase()];
      if (same != null) {
        folderMap[id] = same;
        continue;
      }
      final newFolderId = allIds.contains(id) ? newId() : id;
      await t.insert('folders', {
        for (final e in f.entries)
          if (folderCols.contains(e.key)) e.key: e.value,
        'id': newFolderId,
        'name': name,
        'sort_order': ++order,
        'created_at': f['created_at'] ?? now,
        'updated_at': now,
        'deleted': 0,
        'dirty': 1,
      });
      folderMap[id] = newFolderId;
      byName[name.toLowerCase()] = newFolderId;
      allIds.add(newFolderId);
      addedFolders++;
    }

    final savedUrls = <String>{
      for (final r in await t.query('posts', columns: ['url', 'source_url'], where: 'deleted = 0')) ...[
        r['url'] as String,
        r['source_url'] as String,
      ],
    };
    final postIds = {
      for (final r in await t.query('posts', columns: ['id'])) r['id'] as String,
    };

    for (final p in posts) {
      final url = p['url'] as String?;
      if (url == null || url.isEmpty || p['platform'] == null) continue;
      final source = p['source_url'] as String? ?? url;
      if (savedUrls.contains(url) || savedUrls.contains(source)) {
        skipped++;
        continue;
      }
      final id = p['id'] as String?;
      final newPostId = id == null || postIds.contains(id) ? newId() : id;
      await t.insert('posts', {
        for (final e in p.entries)
          if (postCols.contains(e.key)) e.key: e.value,
        'id': newPostId,
        'url': url,
        'source_url': source,
        'folder_id': folderMap[p['folder_id']] ?? unsortedId,
        'created_at': p['created_at'] ?? now,
        'updated_at': now,
        'needs_suggestion': 0,
        'deleted': 0,
        'dirty': 1,
      });
      savedUrls
        ..add(url)
        ..add(source);
      postIds.add(newPostId);
      addedPosts++;
    }
  });

  return RestoreResult(folders: addedFolders, posts: addedPosts, skipped: skipped);
}
