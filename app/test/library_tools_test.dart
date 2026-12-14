import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stash/data/backup.dart';
import 'package:stash/data/repo.dart';
import 'package:stash/data/samples.dart';
import 'package:stash/models.dart';
import 'package:stash/services/link_parser.dart';
import 'package:stash/ui/folder_screen.dart';

// Each library gets its own file: every in-memory path opens the same database.
var _n = 0;
Future<Repo> _open() async {
  final dir = await Directory.systemTemp.createTemp('stash_test');
  return Repo.open(path: '${dir.path}/lib${_n++}.db', factory: databaseFactoryFfiNoIsolate);
}

Future<String> _save(Repo repo, String url, String folderId, {String? note}) => repo.insertPost(
  link: canonicalize(url)!,
  sourceUrl: url,
  folderId: folderId,
  meta: PostMeta(url: url, resolved: true, caption: 'caption for $url', ok: true),
  note: note,
);

void main() {
  sqfliteFfiInit();

  test('Pinterest links: pins, boards and short links', () {
    final pin = canonicalize('https://de.pinterest.com/pin/pasta-salad--123456789012/?utm=x')!;
    expect(pin.platform, Platform2.pinterest);
    expect(pin.url, 'https://www.pinterest.com/pin/123456789012/');
    final board = canonicalize('https://www.pinterest.co.uk/Ana_Lee/dinner-ideas/quick/?invite=1')!;
    expect(board.url, 'https://www.pinterest.com/Ana_Lee/dinner-ideas/');
    expect(board.author, 'ana_lee');
    expect(canonicalize('https://pin.it/3xYz')!.needsResolve, isTrue);
    expect(canonicalize('https://www.pinterest.com/ideas/pasta/123/')!.author, isNull);
    expect(mayHaveSlides('https://www.instagram.com/p/ABC/'), isTrue);
    expect(mayHaveSlides('https://www.tiktok.com/@a/photo/123'), isTrue);
    expect(mayHaveSlides('https://www.youtube.com/watch?v=dQw4w9WgXcQ'), isFalse);
  });

  test('photo lists are saved, kept by older syncs and refreshed', () async {
    final repo = await _open();
    final id = await repo.insertPost(
      link: canonicalize('https://www.instagram.com/p/ABC/')!,
      sourceUrl: 'https://www.instagram.com/p/ABC/',
      folderId: unsortedId,
      meta: const PostMeta(
        url: 'https://www.instagram.com/p/ABC/',
        resolved: true,
        thumbnailUrl: 'https://img/1.jpg',
        media: ['https://img/1.jpg', 'https://img/2.jpg', 'https://img/3.jpg'],
        ok: true,
      ),
    );
    expect((await repo.post(id))!.media, hasLength(3));
    await repo.setPictures(id, 'https://img/new1.jpg', ['https://img/new1.jpg', 'https://img/new2.jpg']);
    final p = (await repo.post(id))!;
    expect(p.thumbnailUrl, 'https://img/new1.jpg');
    expect(p.media, ['https://img/new1.jpg', 'https://img/new2.jpg']);
    // A refresh that found no list keeps the old one.
    await repo.setPictures(id, null, const []);
    expect((await repo.post(id))!.media, hasLength(2));
    expect(decodeMedia('{oops'), isEmpty);
    expect(decodeMedia('["javascript:x","https://ok/1.jpg"]'), ['https://ok/1.jpg']);
    await repo.db.close();
  });

  test('deleted posts come back with restore (Undo)', () async {
    final repo = await _open();
    final id = await _save(repo, 'https://www.tiktok.com/@a/video/1', unsortedId);
    await repo.deletePosts([id]);
    expect(await repo.posts(), isEmpty);
    await repo.restorePosts([id]);
    expect((await repo.posts()).single.id, id);
    await repo.db.close();
  });

  test('a backup restores into another library without duplicates', () async {
    final a = await _open();
    final recipes = await a.createFolder('Recipes', emoji: '🍳');
    final travel = await a.createFolder('Travel', emoji: '✈️');
    final p1 = await _save(a, 'https://www.tiktok.com/@chef/video/1', recipes.id, note: 'try this');
    await _save(a, 'https://www.tiktok.com/@chef/video/2', travel.id);
    await a.setFavorites([p1], true);
    final gone = await _save(a, 'https://www.tiktok.com/@chef/video/3', travel.id);
    await a.deletePosts([gone]);
    final json = await exportLibrary(a);

    // A second library that already has a "recipes" folder and one of the posts.
    final b = await _open();
    final existing = await b.createFolder('recipes');
    await _save(b, 'https://www.tiktok.com/@chef/video/2', unsortedId);

    final r = await importLibrary(b, json);
    expect(r.posts, 1);
    expect(r.skipped, 1);
    expect(r.folders, 1, reason: 'Travel is new, Recipes matches the existing folder by name');

    final restored = (await b.posts()).firstWhere((p) => p.url.endsWith('/1'));
    expect(restored.folderId, existing.id);
    expect(restored.note, 'try this');
    expect(restored.favorite, isTrue);
    expect((await b.posts()).any((p) => p.url.endsWith('/3')), isFalse, reason: 'deleted posts are not exported');

    // Restoring the same file again adds nothing.
    final again = await importLibrary(b, json);
    expect((again.posts, again.folders), (0, 0));

    await expectLater(importLibrary(b, '{"hello": 1}'), throwsA(isA<BackupFormatException>()));
    await expectLater(importLibrary(b, 'not json'), throwsA(isA<BackupFormatException>()));
    await a.db.close();
    await b.db.close();
  });

  test('examples can be added and removed without touching your own posts', () async {
    final repo = await _open();
    await addSamples(repo);
    final ids = await samplePostIds(repo);
    expect(ids, hasLength(5));
    expect((await repo.folders()).map((f) => f.name), containsAll(['Recipes', 'Travel', 'Workouts']));
    // A post of your own in an example folder keeps that folder.
    final recipes = (await repo.folders()).firstWhere((f) => f.name == 'Recipes');
    await _save(repo, 'https://www.tiktok.com/@me/video/9', recipes.id);
    await removeSamples(repo);
    expect(await samplePostIds(repo), isEmpty);
    expect((await repo.posts()).single.url, 'https://www.tiktok.com/@me/video/9');
    expect((await repo.folders()).map((f) => f.name).toSet(), {'Unsorted', 'Recipes'});
    await repo.db.close();
  });

  test('sorting posts', () {
    Post post(String id, int day, {bool watched = false, bool favorite = false, Platform2 p = Platform2.tiktok}) =>
        Post(
          id: id,
          url: 'u$id',
          sourceUrl: 'u$id',
          platform: p,
          folderId: unsortedId,
          createdAt: DateTime(2026, 1, day),
          watched: watched,
          favorite: favorite,
        );
    // Newest first, as the database returns them.
    final posts = [
      post('d', 4, watched: true),
      post('c', 3, favorite: true, p: Platform2.instagram),
      post('b', 2),
      post('a', 1, watched: true, favorite: true),
    ];
    String ids(PostSort s) => sortPosts(posts, s).map((p) => p.id).join();
    expect(ids(PostSort.newest), 'dcba');
    expect(ids(PostSort.oldest), 'abcd');
    expect(ids(PostSort.toWatch), 'cbda');
    expect(ids(PostSort.favorites), 'cadb');
    expect(ids(PostSort.source), 'cdba');
  });
}
