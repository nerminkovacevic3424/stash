import 'dart:convert';

import '../models.dart';
import 'repo.dart';

const _sampleKey = 'sample_posts';

/// A few example folders and posts, so a new library shows what Swoopsy does
/// before anything has been saved. They link to real Wikipedia pages (which
/// open fine and have previews) rather than made-up social posts.
const _samples =
    <(String folder, String emoji, int color, List<(String url, String title, String about, List<String> tags)>)>[
      (
        'Recipes',
        '🍳',
        2,
        [
          (
            'https://en.wikipedia.org/wiki/Carbonara',
            'Spaghetti carbonara',
            'The classic Roman pasta: eggs, cheese, guanciale and black pepper, no cream',
            ['pasta', 'quick dinner'],
          ),
          (
            'https://en.wikipedia.org/wiki/Banana_bread',
            'Banana bread',
            'An easy loaf that uses up overripe bananas',
            ['baking'],
          ),
        ],
      ),
      (
        'Travel',
        '✈️',
        6,
        [
          (
            'https://en.wikipedia.org/wiki/Lisbon',
            'Lisbon',
            'Hills, trams and pastel de nata: ideas for a weekend in Lisbon',
            ['city break', 'portugal'],
          ),
          (
            'https://en.wikipedia.org/wiki/Glacier_Express',
            'Glacier Express',
            'A slow, scenic train ride through the Swiss Alps',
            ['trains', 'switzerland'],
          ),
        ],
      ),
      (
        'Workouts',
        '🏋️',
        4,
        [
          (
            'https://en.wikipedia.org/wiki/Plank_(exercise)',
            'Plank',
            'A simple core exercise you can do anywhere, no equipment',
            ['core', 'no equipment'],
          ),
        ],
      ),
    ];

/// The ids of example posts still in the library.
Future<List<String>> samplePostIds(Repo repo) async {
  final raw = await repo.kv(_sampleKey);
  if (raw == null) return const [];
  final ids = (jsonDecode(raw) as List).cast<String>();
  if (ids.isEmpty) return const [];
  final rows = await repo.db.query(
    'posts',
    columns: ['id'],
    where: 'deleted = 0 AND id IN (${List.filled(ids.length, '?').join(',')})',
    whereArgs: ids,
  );
  return [for (final r in rows) r['id'] as String];
}

/// Adds the example folders and posts. Previews are fetched by the usual
/// queue the next time the app is online.
Future<void> addSamples(Repo repo) async {
  final ids = <String>[];
  var age = 0;
  for (final (name, emoji, color, posts) in _samples) {
    final folder = await repo.createFolder(name, emoji: emoji, color: color);
    for (final (url, title, about, tags) in posts) {
      final id = await repo.insertPost(
        link: LinkInfo(platform: Platform2.other, url: url),
        sourceUrl: url,
        folderId: folder.id,
        aiDescription: about,
        aiDone: true,
        tags: tags,
        note: 'Example: $title. Delete it whenever you like.',
      );
      // Spread the dates a little so the library looks lived in.
      await repo.db.rawUpdate('UPDATE posts SET created_at = created_at - ? WHERE id = ?', [
        (age++) * 26 * 3600 * 1000,
        id,
      ]);
      ids.add(id);
    }
  }
  await repo.setKv(_sampleKey, jsonEncode(ids));
}

/// Deletes the example posts, and their folders when nothing else is in them.
Future<void> removeSamples(Repo repo) async {
  final ids = await samplePostIds(repo);
  if (ids.isNotEmpty) {
    final folderIds = {
      for (final r in await repo.db.query(
        'posts',
        columns: ['folder_id'],
        where: 'id IN (${List.filled(ids.length, '?').join(',')})',
        whereArgs: ids,
      ))
        r['folder_id'] as String,
    };
    await repo.deletePosts(ids);
    for (final f in await repo.folders()) {
      if (folderIds.contains(f.id) && f.count == 0) await repo.deleteFolder(f.id, deletePosts: false);
    }
  }
  await repo.setKv(_sampleKey, null);
}
