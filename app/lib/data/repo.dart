import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path/path.dart' as p;
import 'package:path_provider_foundation/path_provider_foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../config.dart';
import '../models.dart';
import 'db_factory_stub.dart' if (dart.library.js_interop) 'db_factory_web.dart';

/// The schema is shared with the iOS Share Extension, which opens the same
/// file directly (ios/StashShare/SharedStore.swift). Keep both in sync.
const schema = <String>[
  '''CREATE TABLE IF NOT EXISTS folders(
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    emoji TEXT NOT NULL DEFAULT '📁',
    color INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted INTEGER NOT NULL DEFAULT 0,
    dirty INTEGER NOT NULL DEFAULT 1)''',
  '''CREATE TABLE IF NOT EXISTS posts(
    id TEXT PRIMARY KEY,
    url TEXT NOT NULL,
    source_url TEXT NOT NULL,
    platform TEXT NOT NULL,
    author TEXT,
    author_name TEXT,
    caption TEXT,
    thumbnail_url TEXT,
    media TEXT,
    note TEXT,
    folder_id TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    meta_status INTEGER NOT NULL DEFAULT 0,
    meta_attempts INTEGER NOT NULL DEFAULT 0,
    needs_suggestion INTEGER NOT NULL DEFAULT 0,
    ai_description TEXT,
    ai_status INTEGER NOT NULL DEFAULT 0,
    favorite INTEGER NOT NULL DEFAULT 0,
    watched INTEGER NOT NULL DEFAULT 0,
    tags TEXT,
    ai_points TEXT,
    ai_place TEXT,
    extract_status INTEGER NOT NULL DEFAULT 0,
    remind_at INTEGER,
    deleted INTEGER NOT NULL DEFAULT 0,
    dirty INTEGER NOT NULL DEFAULT 1)''',
  'CREATE INDEX IF NOT EXISTS posts_folder ON posts(folder_id, created_at)',
  'CREATE INDEX IF NOT EXISTS posts_url ON posts(url)',
  'CREATE INDEX IF NOT EXISTS posts_author ON posts(platform, author)',
  // The share sheet's duplicate check matches the as-shared link too; without
  // this it read every row on each share.
  'CREATE INDEX IF NOT EXISTS posts_source_url ON posts(source_url)',
  // "Newest first" lists across all folders (home screen, All posts).
  'CREATE INDEX IF NOT EXISTS posts_recent ON posts(created_at)',
  // Learned from manual corrections; device-local, never synced.
  '''CREATE TABLE IF NOT EXISTS author_rules(
    platform TEXT NOT NULL,
    author TEXT NOT NULL,
    folder_id TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY(platform, author))''',
  '''CREATE TABLE IF NOT EXISTS keyword_rules(
    keyword TEXT NOT NULL,
    folder_id TEXT NOT NULL,
    weight INTEGER NOT NULL,
    PRIMARY KEY(keyword, folder_id))''',
  'CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)',
  "INSERT OR IGNORE INTO folders(id, name, emoji, color, sort_order, created_at, updated_at) VALUES('unsorted', 'Unsorted', '📥', 0, -1, 0, 0)",
];

/// Indexes on columns that older databases only gain through the migrations
/// in [Repo.open], so they are created after those run.
const lateIndexes = <String>[
  // Small partial indexes for the background queue and sync, which otherwise
  // scanned the whole table on every launch and resume.
  'CREATE INDEX IF NOT EXISTS posts_pending_meta ON posts(created_at) WHERE deleted = 0 AND meta_status = 0',
  'CREATE INDEX IF NOT EXISTS posts_pending_ai ON posts(created_at) WHERE deleted = 0 AND ai_status = 0',
  'CREATE INDEX IF NOT EXISTS posts_dirty ON posts(id) WHERE dirty = 1',
  'CREATE INDEX IF NOT EXISTS folders_dirty ON folders(id) WHERE dirty = 1',
];

int _now() => DateTime.now().millisecondsSinceEpoch;

final _rng = Random.secure();
String newId() => List.generate(16, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

class Repo {
  Repo(this.db);
  final Database db;

  static Future<String> defaultPath() async {
    if (kIsWeb) return 'stash.db';
    if (Platform.isIOS) {
      try {
        final dir = await PathProviderFoundation().getContainerPath(appGroupIdentifier: await _iosAppGroupId());
        if (dir != null) return p.join(dir, 'stash.db');
      } catch (_) {
        // App Group not configured yet; fall through to the app's own sandbox.
      }
    }
    return p.join(await getDatabasesPath(), 'stash.db');
  }

  /// The App Group this build was signed with. AltStore and SideStore rename
  /// it when signing with a free Apple ID; the iOS side reports the real one.
  static Future<String> _iosAppGroupId() async {
    try {
      final id = await const MethodChannel('stash/appgroup').invokeMethod<String>('id');
      if (id != null && id.isNotEmpty) return id;
    } catch (_) {
      // Older native side without the channel: use the default.
    }
    return Config.appGroupId;
  }

  static Future<Repo> open({String? path, DatabaseFactory? factory}) async {
    final f = factory ?? webDatabaseFactory ?? databaseFactory;
    final db = await f.openDatabase(
      path ?? await defaultPath(),
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          // The share sheet runs in another process and writes the same file.
          for (final pragma in const ['PRAGMA journal_mode=WAL', 'PRAGMA busy_timeout=3000']) {
            try {
              await db.rawQuery(pragma);
            } catch (_) {}
          }
        },
        onOpen: (db) async {
          for (final sql in schema) {
            await db.execute(sql);
          }
          // Columns added after the first release.
          final have = {for (final c in await db.rawQuery('PRAGMA table_info(posts)')) c['name']};
          if (!have.contains('ai_description')) await db.execute('ALTER TABLE posts ADD COLUMN ai_description TEXT');
          if (!have.contains('ai_status')) {
            await db.execute('ALTER TABLE posts ADD COLUMN ai_status INTEGER NOT NULL DEFAULT 0');
          }
          if (!have.contains('favorite')) {
            await db.execute('ALTER TABLE posts ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0');
          }
          const added = {
            'watched': 'INTEGER NOT NULL DEFAULT 0',
            'tags': 'TEXT',
            'ai_points': 'TEXT',
            'ai_place': 'TEXT',
            'extract_status': 'INTEGER NOT NULL DEFAULT 0',
            'remind_at': 'INTEGER',
            'media': 'TEXT',
          };
          for (final e in added.entries) {
            if (!have.contains(e.key)) await db.execute('ALTER TABLE posts ADD COLUMN ${e.key} ${e.value}');
          }
          for (final sql in lateIndexes) {
            await db.execute(sql);
          }
        },
      ),
    );
    return Repo(db);
  }

  // ---- key/value ----

  Future<String?> kv(String key) async {
    final r = await db.query('kv', where: 'key = ?', whereArgs: [key]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  Future<void> setKv(String key, String? value) =>
      db.insert('kv', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);

  // ---- folders ----

  Future<List<Folder>> folders() async {
    final rows = await db.rawQuery('''
      SELECT f.*, (SELECT COUNT(*) FROM posts p WHERE p.folder_id = f.id AND p.deleted = 0) AS cnt
      FROM folders f WHERE f.deleted = 0 ORDER BY f.sort_order, f.created_at''');
    // Three newest covers per folder. One small indexed lookup per folder
    // (sent together in one batch) instead of ranking every post in a window.
    final covers = await _newestPerFolder(
      [for (final r in rows) r['id'] as String],
      'thumbnail_url',
      'thumbnail_url IS NOT NULL',
    );
    return [for (final r in rows) Folder.fromRow(r, covers: covers[r['id']] ?? const [])];
  }

  /// Up to [n] values of [column] from each folder's newest posts matching [filter].
  Future<Map<String, List<String>>> _newestPerFolder(
    List<String> folderIds,
    String column,
    String filter, {
    int n = 3,
  }) async {
    if (folderIds.isEmpty) return {};
    final b = db.batch();
    for (final id in folderIds) {
      b.query(
        'posts',
        columns: [column],
        where: 'folder_id = ? AND deleted = 0 AND $filter',
        whereArgs: [id],
        orderBy: 'created_at DESC',
        limit: n,
      );
    }
    final results = await b.commit();
    return {
      for (var i = 0; i < folderIds.length; i++)
        if ((results[i] as List).isNotEmpty)
          folderIds[i]: [for (final r in results[i] as List) (r as Map)[column] as String],
    };
  }

  Future<Folder?> folder(String id) async {
    final r = await db.query('folders', where: 'id = ? AND deleted = 0', whereArgs: [id]);
    return r.isEmpty ? null : Folder.fromRow(r.first);
  }

  /// Returns the existing folder when one already has this name.
  Future<Folder> createFolder(String name, {String emoji = '📁', int? color}) async {
    name = name.trim();
    final existing = await db.query('folders', where: 'deleted = 0 AND name = ? COLLATE NOCASE', whereArgs: [name]);
    if (existing.isNotEmpty) return Folder.fromRow(existing.first);
    final n = Sqflite.firstIntValue(await db.rawQuery('SELECT COALESCE(MAX(sort_order), 0) + 1 FROM folders'))!;
    final now = _now();
    final row = {
      'id': newId(),
      'name': name,
      'emoji': emoji,
      'color': color ?? n % 8,
      'sort_order': n,
      'created_at': now,
      'updated_at': now,
    };
    await db.insert('folders', row);
    return Folder.fromRow(row);
  }

  Future<void> updateFolder(String id, {String? name, String? emoji, int? color}) => db.update(
    'folders',
    {'name': ?name?.trim(), 'emoji': ?emoji, 'color': ?color, 'updated_at': _now(), 'dirty': 1},
    where: 'id = ?',
    whereArgs: [id],
  );

  /// Deletes a folder; its posts are deleted too, or moved to Unsorted.
  Future<void> deleteFolder(String id, {required bool deletePosts}) async {
    if (id == unsortedId) return;
    final now = _now();
    await db.transaction((t) async {
      await t.update(
        'posts',
        deletePosts
            ? {'deleted': 1, 'updated_at': now, 'dirty': 1}
            : {'folder_id': unsortedId, 'updated_at': now, 'dirty': 1},
        where: 'folder_id = ? AND deleted = 0',
        whereArgs: [id],
      );
      await t.update('folders', {'deleted': 1, 'updated_at': now, 'dirty': 1}, where: 'id = ?', whereArgs: [id]);
      await t.delete('author_rules', where: 'folder_id = ?', whereArgs: [id]);
      await t.delete('keyword_rules', where: 'folder_id = ?', whereArgs: [id]);
    });
  }

  Future<void> reorderFolders(List<String> ids) async {
    final now = _now();
    final b = db.batch();
    for (var i = 0; i < ids.length; i++) {
      b.update('folders', {'sort_order': i, 'updated_at': now, 'dirty': 1}, where: 'id = ?', whereArgs: [ids[i]]);
    }
    await b.commit(noResult: true);
  }

  // ---- posts ----

  Future<List<Post>> posts({
    String? folderId,
    Platform2? platform,
    String? query,
    int? limit,
    bool? favorite,
    bool? watched,
    String? tag,
  }) async {
    final where = ['deleted = 0'];
    final args = <Object?>[];
    if (favorite != null) where.add('favorite = ${favorite ? 1 : 0}');
    if (watched != null) where.add('watched = ${watched ? 1 : 0}');
    if (tag != null) {
      where.add('tags LIKE ?');
      args.add('%,$tag,%');
    }
    if (folderId != null) {
      where.add('folder_id = ?');
      args.add(folderId);
    }
    if (platform != null) {
      where.add('platform = ?');
      args.add(platform.name);
    }
    final q = query?.trim() ?? '';
    if (q.isNotEmpty) {
      final like = '%${q.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
      where.add(
        "(tags LIKE ? ESCAPE '\\' OR ai_description LIKE ? ESCAPE '\\' OR caption LIKE ? ESCAPE '\\' OR author LIKE ? ESCAPE '\\' OR author_name LIKE ? ESCAPE '\\' OR note LIKE ? ESCAPE '\\')",
      );
      args.addAll([like, like, like, like, like, like]);
    }
    final rows = await db.query(
      'posts',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(Post.fromRow).toList();
  }

  /// The saved post matching any of [urls] (canonical or as-shared), if any.
  Future<Post?> findByUrl(Iterable<String> urls) async {
    final list = urls.toSet().toList();
    if (list.isEmpty) return null;
    final marks = List.filled(list.length, '?').join(',');
    final r = await db.query(
      'posts',
      where: 'deleted = 0 AND (url IN ($marks) OR source_url IN ($marks))',
      whereArgs: [...list, ...list],
      limit: 1,
    );
    return r.isEmpty ? null : Post.fromRow(r.first);
  }

  Future<String> insertPost({
    required LinkInfo link,
    required String sourceUrl,
    required String folderId,
    PostMeta? meta,
    String? note,
    bool needsSuggestion = false,
    String? aiDescription,
    bool aiDone = false,
    List<String> tags = const [],
    DateTime? remindAt,
  }) async {
    final id = newId();
    final now = _now();
    await db.insert('posts', {
      'id': id,
      'url': meta?.url ?? link.url,
      'source_url': sourceUrl,
      'platform': link.platform.name,
      'author': meta?.author ?? link.author,
      'author_name': meta?.authorName,
      'caption': meta?.caption,
      'thumbnail_url': meta?.thumbnailUrl,
      'media': meta == null ? null : encodeMedia(meta.media),
      'note': _blankToNull(note),
      'folder_id': folderId,
      'created_at': now,
      'updated_at': now,
      'meta_status': meta != null && meta.ok ? 1 : 0,
      'needs_suggestion': needsSuggestion ? 1 : 0,
      'ai_description': aiDescription,
      'ai_status': aiDone ? 1 : 0,
      'tags': encodeTags(tags),
      'remind_at': remindAt?.millisecondsSinceEpoch,
    });
    return id;
  }

  /// Stores fetched metadata. If resolving a short link reveals that the post
  /// was already saved under its canonical URL, the newer copy is dropped.
  Future<void> applyMeta(String postId, PostMeta meta) async {
    final now = _now();
    final dup = await db.query(
      'posts',
      columns: ['id'],
      where: 'deleted = 0 AND url = ? AND id != ?',
      whereArgs: [meta.url, postId],
      limit: 1,
    );
    if (dup.isNotEmpty) {
      await db.update('posts', {'deleted': 1, 'updated_at': now, 'dirty': 1}, where: 'id = ?', whereArgs: [postId]);
      return;
    }
    await db.rawUpdate(
      '''UPDATE posts SET url = ?, author = COALESCE(?, author), author_name = COALESCE(?, author_name),
           caption = COALESCE(?, caption), thumbnail_url = COALESCE(?, thumbnail_url), media = COALESCE(?, media),
           meta_status = ?, meta_attempts = meta_attempts + 1, updated_at = ?, dirty = 1
         WHERE id = ?''',
      [meta.url, meta.author, meta.authorName, meta.caption, meta.thumbnailUrl, encodeMedia(meta.media), meta.ok ? 1 : 0, now, postId],
    );
    await _giveUpIfStale(postId);
  }

  /// Fresh picture addresses for a post (Instagram's and TikTok's expire).
  Future<void> setPictures(String postId, String? thumbnail, List<String> media) async {
    await db.rawUpdate(
      '''UPDATE posts SET thumbnail_url = COALESCE(?, thumbnail_url), media = COALESCE(?, media), updated_at = ?, dirty = 1
         WHERE id = ?''',
      [thumbnail, encodeMedia(media), _now(), postId],
    );
  }

  /// The backend answered but had nothing for this post.
  Future<void> metaFailed(String postId) async {
    await db.rawUpdate('UPDATE posts SET meta_attempts = meta_attempts + 1 WHERE id = ?', [postId]);
    await _giveUpIfStale(postId);
  }

  // Stop retrying posts the platform will not describe (private, removed…).
  Future<void> _giveUpIfStale(String postId) => db.rawUpdate(
    'UPDATE posts SET meta_status = 2 WHERE id = ? AND meta_status = 0 AND meta_attempts >= 5',
    [postId],
  );

  Future<void> movePosts(Iterable<String> ids, String folderId) async {
    final now = _now();
    final b = db.batch();
    for (final id in ids) {
      b.update(
        'posts',
        {'folder_id': folderId, 'needs_suggestion': 0, 'updated_at': now, 'dirty': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    await b.commit(noResult: true);
  }

  /// The platforms that have posts in this scope, most used first.
  Future<List<Platform2>> platforms({String? folderId, bool? favorite, bool? watched, String? tag}) async {
    final where = [
      'deleted = 0',
      if (folderId != null) 'folder_id = ?',
      if (favorite != null) 'favorite = ${favorite ? 1 : 0}',
      if (watched != null) 'watched = ${watched ? 1 : 0}',
      if (tag != null) 'tags LIKE ?',
    ];
    final rows = await db.rawQuery(
      'SELECT platform FROM posts WHERE ${where.join(' AND ')} GROUP BY platform ORDER BY COUNT(*) DESC',
      [?folderId, if (tag != null) '%,$tag,%'],
    );
    return [for (final r in rows) Platform2.parse(r['platform'] as String?)];
  }

  /// Total, favorite and not-yet-watched post counts, for the home screen.
  Future<(int, int, int)> counts() async {
    final r = (await db.rawQuery(
      'SELECT COUNT(*) AS n, COALESCE(SUM(favorite), 0) AS f, COALESCE(SUM(1 - watched), 0) AS u '
      'FROM posts WHERE deleted = 0',
    )).first;
    return (r['n'] as int, r['f'] as int, r['u'] as int);
  }

  /// The most used tags with how many posts carry each, most used first.
  Future<List<MapEntry<String, int>>> topTags({int limit = 12}) async {
    final rows = await db.query('posts', columns: ['tags'], where: 'deleted = 0 AND tags IS NOT NULL');
    final counts = <String, int>{};
    for (final r in rows) {
      for (final t in decodeTags(r['tags'] as String?)) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    final sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(limit).toList();
  }

  Future<void> _setFlag(Iterable<String> ids, Map<String, Object?> values) async {
    final now = _now();
    final b = db.batch();
    for (final id in ids) {
      b.update('posts', {...values, 'updated_at': now, 'dirty': 1}, where: 'id = ?', whereArgs: [id]);
    }
    await b.commit(noResult: true);
  }

  Future<void> setWatched(Iterable<String> ids, bool watched) => _setFlag(ids, {'watched': watched ? 1 : 0});

  Future<void> setFavorites(Iterable<String> ids, bool favorite) => _setFlag(ids, {'favorite': favorite ? 1 : 0});

  Future<void> deletePosts(Iterable<String> ids) => _setFlag(ids, {'deleted': 1});

  /// Brings back posts removed with [deletePosts] or [deletePost] (Undo).
  Future<void> restorePosts(Iterable<String> ids) => _setFlag(ids, {'deleted': 0});

  /// Null clears the reminder.
  Future<void> setReminder(String id, DateTime? when) => _setFlag([id], {'remind_at': when?.millisecondsSinceEpoch});

  /// Moves everything from one folder into another and removes the first.
  Future<void> mergeFolders(String fromId, String intoId) async {
    if (fromId == intoId || fromId == unsortedId) return;
    final now = _now();
    await db.transaction((t) async {
      await t.update(
        'posts',
        {'folder_id': intoId, 'updated_at': now, 'dirty': 1},
        where: 'folder_id = ? AND deleted = 0',
        whereArgs: [fromId],
      );
      await t.update('folders', {'deleted': 1, 'updated_at': now, 'dirty': 1}, where: 'id = ?', whereArgs: [fromId]);
      await t.update('author_rules', {'folder_id': intoId}, where: 'folder_id = ?', whereArgs: [fromId]);
      await t.delete('keyword_rules', where: 'folder_id = ?', whereArgs: [fromId]);
    });
  }

  Future<void> setFavorite(String id, bool favorite) => db.update(
    'posts',
    {'favorite': favorite ? 1 : 0, 'updated_at': _now(), 'dirty': 1},
    where: 'id = ?',
    whereArgs: [id],
  );

  Future<void> setNote(String id, String? note) => db.update(
    'posts',
    {'note': _blankToNull(note), 'updated_at': _now(), 'dirty': 1},
    where: 'id = ?',
    whereArgs: [id],
  );

  Future<void> deletePost(String id) =>
      db.update('posts', {'deleted': 1, 'updated_at': _now(), 'dirty': 1}, where: 'id = ?', whereArgs: [id]);

  Future<void> clearNeedsSuggestion(String id) =>
      db.update('posts', {'needs_suggestion': 0}, where: 'id = ?', whereArgs: [id]);

  Future<List<Post>> pendingMeta() async => (await db.query(
    'posts',
    where: 'deleted = 0 AND meta_status = 0',
    orderBy: 'created_at',
  )).map(Post.fromRow).toList();

  /// Posts with metadata that the AI has not looked at yet.
  Future<List<Post>> pendingAi() async => (await db.query(
    'posts',
    where: 'deleted = 0 AND ai_status = 0 AND meta_status != 0',
    orderBy: 'created_at',
  )).map(Post.fromRow).toList();

  /// Records the AI's description and tags (either may be empty) and marks
  /// the post as seen.
  Future<void> setAi(String postId, String? description, {List<String> tags = const []}) => db.rawUpdate(
    'UPDATE posts SET ai_description = COALESCE(?, ai_description), tags = COALESCE(?, tags), ai_status = 1, '
    'updated_at = ?, dirty = 1 WHERE id = ?',
    [description, encodeTags(tags), _now(), postId],
  );

  /// Described posts whose caption is long enough to hold something practical
  /// and has not been mined yet.
  Future<List<Post>> pendingExtract() async => (await db.query(
    'posts',
    where: 'deleted = 0 AND ai_status = 1 AND extract_status = 0 AND LENGTH(COALESCE(caption, \'\')) >= 60',
    orderBy: 'created_at DESC',
    limit: 20,
  )).map(Post.fromRow).toList();

  Future<void> setExtract(String postId, List<String> points, String? place) => db.rawUpdate(
    'UPDATE posts SET ai_points = ?, ai_place = ?, extract_status = 1, updated_at = ?, dirty = 1 WHERE id = ?',
    [points.isEmpty ? null : jsonEncode(points), place, _now(), postId],
  );

  Future<Post?> post(String id) async {
    final r = await db.query('posts', where: 'id = ? AND deleted = 0', whereArgs: [id]);
    return r.isEmpty ? null : Post.fromRow(r.first);
  }

  // ---- suggestion inputs & learning ----

  Future<String?> authorRule(Platform2 platform, String author) async {
    final r = await db.rawQuery(
      '''SELECT r.folder_id FROM author_rules r JOIN folders f ON f.id = r.folder_id AND f.deleted = 0
         WHERE r.platform = ? AND r.author = ?''',
      [platform.name, author.toLowerCase()],
    );
    return r.isEmpty ? null : r.first['folder_id'] as String;
  }

  /// The folder this author's posts were saved to most often (ties: most recent).
  Future<String?> authorHistory(Platform2 platform, String author, {String? excludePostId}) async {
    final r = await db.rawQuery(
      '''SELECT p.folder_id FROM posts p JOIN folders f ON f.id = p.folder_id AND f.deleted = 0
         WHERE p.deleted = 0 AND p.platform = ? AND p.author = ? AND p.folder_id != 'unsorted' AND p.id != ?
         GROUP BY p.folder_id ORDER BY COUNT(*) DESC, MAX(p.created_at) DESC LIMIT 1''',
      [platform.name, author.toLowerCase(), excludePostId ?? ''],
    );
    return r.isEmpty ? null : r.first['folder_id'] as String;
  }

  /// Summed learned weight per folder for [keywords], best first.
  Future<List<MapEntry<String, int>>> keywordScores(List<String> keywords) async {
    if (keywords.isEmpty) return [];
    final marks = List.filled(keywords.length, '?').join(',');
    final r = await db.rawQuery('''SELECT k.folder_id, SUM(k.weight) AS score FROM keyword_rules k
         JOIN folders f ON f.id = k.folder_id AND f.deleted = 0
         WHERE k.keyword IN ($marks) GROUP BY k.folder_id ORDER BY score DESC''', keywords);
    return [for (final row in r) MapEntry(row['folder_id'] as String, row['score'] as int)];
  }

  /// Records a manual folder choice so future suggestions follow it.
  /// [keywords] maps keyword -> weight; [rejectedFolderId] is the suggestion
  /// the user overrode, whose matching keyword rules are weakened.
  Future<void> learn({
    required Platform2 platform,
    required String folderId,
    String? author,
    Map<String, int> keywords = const {},
    String? rejectedFolderId,
  }) async {
    if (folderId == unsortedId) return;
    await db.transaction((t) async {
      if (author != null && author.isNotEmpty) {
        await t.insert('author_rules', {
          'platform': platform.name,
          'author': author.toLowerCase(),
          'folder_id': folderId,
          'updated_at': _now(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final e in keywords.entries) {
        await t.rawInsert(
          '''INSERT INTO keyword_rules(keyword, folder_id, weight) VALUES(?, ?, ?)
             ON CONFLICT(keyword, folder_id) DO UPDATE SET weight = MIN(weight + excluded.weight, 50)''',
          [e.key, folderId, e.value],
        );
        if (rejectedFolderId != null && rejectedFolderId != folderId) {
          await t.rawUpdate('UPDATE keyword_rules SET weight = weight - 1 WHERE keyword = ? AND folder_id = ?', [
            e.key,
            rejectedFolderId,
          ]);
        }
      }
      await t.delete('keyword_rules', where: 'weight <= 0');
    });
  }

  /// What each folder holds, as context for the AI: up to four recent posts
  /// (the AI description when there is one, which reads far better than a
  /// raw caption) and the folder's most common tags.
  Future<Map<String, FolderContext>> folderContext() async {
    final r = await db.rawQuery('''
      SELECT folder_id, text FROM (
        SELECT folder_id, COALESCE(NULLIF(ai_description, ''), caption) AS text,
          ROW_NUMBER() OVER (PARTITION BY folder_id ORDER BY (ai_description IS NULL OR ai_description = ''), created_at DESC) AS n
        FROM posts WHERE deleted = 0 AND COALESCE(NULLIF(ai_description, ''), caption, '') != '')
      WHERE n <= 4''');
    final examples = <String, List<String>>{};
    for (final row in r) {
      examples.putIfAbsent(row['folder_id'] as String, () => []).add(row['text'] as String);
    }
    final tagRows = await db.query('posts', columns: ['folder_id', 'tags'], where: 'deleted = 0 AND tags IS NOT NULL');
    final tagCounts = <String, Map<String, int>>{};
    for (final row in tagRows) {
      final counts = tagCounts.putIfAbsent(row['folder_id'] as String, () => {});
      for (final t in decodeTags(row['tags'] as String?)) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    return {
      for (final id in {...examples.keys, ...tagCounts.keys})
        id: FolderContext(
          examples: examples[id] ?? const [],
          tags: [
            for (final e
                in ((tagCounts[id] ?? const {}).entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(8))
              e.key,
          ],
        ),
    };
  }

  /// The strongest learned keyword → folder pairs, as hints for the LLM.
  Future<List<Map<String, String>>> keywordHints() async {
    final r = await db.rawQuery('''
      SELECT k.keyword, k.folder_id FROM keyword_rules k JOIN folders f ON f.id = k.folder_id AND f.deleted = 0
      ORDER BY k.weight DESC LIMIT 40''');
    return [
      for (final row in r) {'keyword': row['keyword'] as String, 'folderId': row['folder_id'] as String},
    ];
  }
}

String? _blankToNull(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();
