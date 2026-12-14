import 'package:sqflite/sqflite.dart';

import '../data/repo.dart';
import 'api.dart';
import 'auth.dart';

const _folderCols = ['id', 'name', 'emoji', 'color', 'sort_order', 'created_at', 'updated_at'];
const _postCols = [
  'id',
  'url',
  'source_url',
  'platform',
  'author',
  'author_name',
  'caption',
  'thumbnail_url',
  'note',
  'ai_description',
  'favorite',
  'watched',
  'tags',
  'ai_points',
  'ai_place',
  'folder_id',
  'created_at',
  'updated_at',
  'media',
];

/// Keeps the library in step across the phone, the web app and any other
/// device signed in to the same account, through the Swoopsy server
/// (backend/lib/sync.js).
///
/// Local SQLite stays the source of truth. Each sync pulls rows changed on the
/// server since the last cursor (a server sequence number), keeps whichever
/// copy has the newer `updated_at` (last write wins, deletes are tombstones),
/// then pushes rows flagged `dirty`.
class SyncService {
  SyncService(this.repo, this.api, this.auth);
  final Repo repo;
  final Api api;
  final Auth auth;
  Future<bool>? _running;

  static const _ownerKey = 'sync_uid';

  bool get enabled => auth.hasAccount;

  /// Called on sign-in, before the library is shown. Decides what happens
  /// to the library already on this device:
  ///
  /// * never synced (a guest library, or one from before accounts): it is
  ///   kept and uploaded into the account on the next sync;
  /// * synced with this same account before: kept, sync carries on;
  /// * belongs to another account: cleared, then this account's is downloaded.
  Future<void> adopt(String userId) async {
    final owner = await repo.kv(_ownerKey);
    if (owner == userId) return;
    if (owner != null) await clearLibrary();
    await repo.db.update('folders', {'dirty': 1});
    await repo.db.update('posts', {'dirty': 1});
    await repo.setKv(_ownerKey, userId);
  }

  /// Removes the library from this device (sign-out, deleted account).
  Future<void> clearLibrary() async {
    await repo.db.transaction((t) async {
      for (final table in const ['posts', 'folders', 'author_rules', 'keyword_rules']) {
        await t.delete(table);
      }
      await t.delete('kv', where: "key LIKE 'sync\\_%' ESCAPE '\\' OR key IN ('sample_posts', 'last_folder')");
      await t.execute(schema.last); // the Unsorted folder
    });
  }

  /// Rows not yet on the server.
  Future<int> unsynced() async =>
      Sqflite.firstIntValue(
        await repo.db.rawQuery(
          'SELECT (SELECT COUNT(*) FROM posts WHERE dirty = 1) + (SELECT COUNT(*) FROM folders WHERE dirty = 1)',
        ),
      ) ??
      0;

  /// Returns true when local data changed. Throws on network errors; signs
  /// out if the server no longer accepts the session.
  ///
  /// A call made while a sync runs waits for that one instead of starting another.
  Future<bool> sync() {
    final uid = auth.user?.id;
    if (!enabled || uid == null) return Future.value(false);
    return _running ??= _sync(uid).whenComplete(() => _running = null);
  }

  Future<bool> _sync(String uid) async {
    try {
      if (await repo.kv(_ownerKey) != uid) await adopt(uid);
      var changed = await _pull('folders', uid, _folderCols);
      changed = await _pull('posts', uid, _postCols) || changed;
      await _push('folders', _folderCols);
      await _push('posts', _postCols);
      await repo.setKv('sync_last', DateTime.now().toIso8601String());
      return changed;
    } on ApiError catch (e) {
      if (e.signedOut) await auth.sessionExpired();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _call(String path, Map<String, Object?> body) =>
      api.call(path, body: body, token: auth.token, timeout: const Duration(seconds: 30));

  Future<bool> _pull(String table, String uid, List<String> cols) async {
    final key = 'sync_seq_${table}_$uid';
    var after = int.tryParse(await repo.kv(key) ?? '') ?? 0;
    var changed = false;
    while (true) {
      final page = await _call('/v1/sync/pull', {'table': table, 'after': after, 'limit': 500});
      final rows = (page['rows'] as List).cast<Map<String, dynamic>>();
      // One transaction per page: a first sync of a big library otherwise
      // committed (and flushed to disk) once per row.
      await repo.db.transaction((txn) async {
        for (final remote in rows) {
          changed = await _apply(txn, table, remote, cols) || changed;
        }
      });
      after = (page['next'] as num).toInt();
      await repo.setKv(key, '$after');
      if (page['more'] != true) break;
    }
    return changed;
  }

  Future<bool> _apply(DatabaseExecutor db, String table, Map<String, dynamic> remote, List<String> cols) async {
    final id = remote['id'] as String;
    final local = await db.query(table, columns: ['updated_at'], where: 'id = ?', whereArgs: [id]);
    if (local.isNotEmpty && (local.first['updated_at'] as int) >= (remote['updated_at'] as int)) return false;

    final deleted = remote['deleted'] == true;
    final row = <String, Object?>{for (final c in cols) c: remote[c], 'deleted': deleted ? 1 : 0, 'dirty': 0};
    if (table == 'posts' && remote['media'] == null && local.isNotEmpty) {
      // Sent by an app that does not know photo lists yet: keep ours.
      final mine = await db.query('posts', columns: ['media'], where: 'id = ?', whereArgs: [id]);
      row['media'] = mine.isEmpty ? null : mine.first['media'];
    }
    if (table == 'posts') {
      row['meta_status'] = (remote['caption'] ?? remote['thumbnail_url']) != null ? 1 : 0;
      row['ai_status'] = remote['ai_description'] != null ? 1 : 0;
      row['extract_status'] = remote['ai_points'] != null || remote['ai_place'] != null ? 1 : 0;
      if (!deleted) {
        // Both devices saved the same link independently: keep the incoming copy.
        await db.update(
          'posts',
          {'deleted': 1, 'updated_at': DateTime.now().millisecondsSinceEpoch, 'dirty': 1},
          where: 'deleted = 0 AND url = ? AND id != ?',
          whereArgs: [remote['url'], id],
        );
      }
    }
    await db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
    return true;
  }

  Future<void> _push(String table, List<String> cols) async {
    final db = repo.db;
    final dirty = await db.query(table, where: 'dirty = 1');
    for (var i = 0; i < dirty.length; i += 200) {
      final chunk = dirty.sublist(i, (i + 200).clamp(0, dirty.length));
      await _call('/v1/sync/push', {
        'table': table,
        'rows': [
          for (final r in chunk) {for (final c in cols) c: r[c], 'deleted': r['deleted'] == 1},
        ],
      });
      final b = db.batch();
      for (final r in chunk) {
        // Leave the flag set if the row was edited while the upload ran.
        b.update(table, {'dirty': 0}, where: 'id = ? AND updated_at = ?', whereArgs: [r['id'], r['updated_at']]);
      }
      await b.commit(noResult: true);
    }
  }
}
