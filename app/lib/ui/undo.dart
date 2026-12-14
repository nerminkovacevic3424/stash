import 'package:flutter/material.dart';

import '../data/store.dart';
import '../models.dart';

/// Shows [message] with an Undo button that runs [undo].
///
/// Deleting and moving happen straight away and can be taken back here,
/// which is friendlier than asking "are you sure?" first.
void showUndo(BuildContext context, String message, Future<void> Function() undo) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        persist: false,
        action: SnackBarAction(label: 'Undo', onPressed: () => undo()),
      ),
    );
}

/// Deletes posts at once and offers Undo.
Future<void> deleteWithUndo(BuildContext context, Store store, List<String> ids) async {
  if (ids.isEmpty) return;
  await store.mutate(() => store.repo.deletePosts(ids));
  if (!context.mounted) return;
  final n = ids.length;
  showUndo(
    context,
    n == 1 ? 'Post deleted' : '$n posts deleted',
    () => store.mutate(() => store.repo.restorePosts(ids)),
  );
}

/// Moves posts to [target] and offers Undo, which puts each post back in the
/// folder it came from.
Future<void> moveWithUndo(BuildContext context, Store store, List<Post> posts, Folder target) async {
  final moving = [
    for (final p in posts)
      if (p.folderId != target.id) p,
  ];
  if (moving.isEmpty) return;
  if (moving.length == 1) {
    // A single move by hand also teaches the folder suggester.
    await store.movePost(moving.first, target.id);
  } else {
    await store.mutate(() => store.repo.movePosts(moving.map((p) => p.id), target.id));
  }
  if (!context.mounted) return;
  final from = <String, List<String>>{};
  for (final p in moving) {
    from.putIfAbsent(p.folderId, () => []).add(p.id);
  }
  final n = moving.length;
  showUndo(
    context,
    n == 1 ? 'Moved to ${target.name}' : 'Moved $n posts to ${target.name}',
    () => store.mutate(() async {
      for (final e in from.entries) {
        await store.repo.movePosts(e.value, e.key);
      }
    }),
  );
}
