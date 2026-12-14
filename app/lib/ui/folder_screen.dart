import 'package:flutter/material.dart';

import '../data/store.dart';
import '../models.dart';
import 'folder_sheets.dart';
import 'post_card.dart';
import 'undo.dart';
import 'widgets.dart';
import 'social/chats_screen.dart';
import 'social/shared_screens.dart';
import 'social/explore_screen.dart';

/// A grid of saved posts: one folder, or (with no [folderId]) every post,
/// optionally narrowed to favorites, not-yet-watched posts or one tag.
///
/// Long-press a post to start selecting; the top bar then acts on the whole
/// selection.
class FolderScreen extends StatefulWidget {
  const FolderScreen({
    super.key,
    required this.store,
    this.folderId,
    this.favoritesOnly = false,
    this.unwatchedOnly = false,
    this.tag,
  });
  final Store store;
  final String? folderId;
  final bool favoritesOnly;
  final bool unwatchedOnly;
  final String? tag;

  @override
  State<FolderScreen> createState() => _FolderScreenState();
}

/// How a folder's posts are ordered. Remembered across visits.
enum PostSort {
  newest('Newest first'),
  oldest('Oldest first'),
  toWatch('Not watched first'),
  favorites('Favorites first'),
  source('By app');

  const PostSort(this.label);
  final String label;
}

const _sortKey = 'post_sort';
const _viewKey = 'post_view';

List<Post> sortPosts(List<Post> posts, PostSort sort) {
  // Posts arrive newest first; a stable sort keeps that as the tie-breaker.
  final list = [...posts];
  int byNewest(Post a, Post b) => b.createdAt.compareTo(a.createdAt);
  switch (sort) {
    case PostSort.newest:
      break;
    case PostSort.oldest:
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    case PostSort.toWatch:
      list.sort((a, b) => a.watched == b.watched ? byNewest(a, b) : (a.watched ? 1 : -1));
    case PostSort.favorites:
      list.sort((a, b) => a.favorite == b.favorite ? byNewest(a, b) : (a.favorite ? -1 : 1));
    case PostSort.source:
      list.sort((a, b) {
        final c = a.platform.label.compareTo(b.platform.label);
        return c != 0 ? c : byNewest(a, b);
      });
  }
  return list;
}

class _FolderScreenState extends State<FolderScreen> {
  List<Post>? _posts;
  PostSort _sort = PostSort.newest;
  bool _asList = false;
  List<Platform2> _platforms = const [];
  Platform2? _platform;
  final _selected = <String>{};

  Store get store => widget.store;
  bool? get _favorite => widget.favoritesOnly ? true : null;
  bool? get _watched => widget.unwatchedOnly ? false : null;
  bool get _selecting => _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    store.addListener(_load);
    _loadPrefs();
    _load();
  }

  Future<void> _loadPrefs() async {
    final sort = await store.repo.kv(_sortKey);
    final view = await store.repo.kv(_viewKey);
    if (!mounted) return;
    setState(() {
      _sort = PostSort.values.firstWhere((s) => s.name == sort, orElse: () => PostSort.newest);
      _asList = view == 'list';
    });
  }

  void _setSort(PostSort sort) {
    setState(() => _sort = sort);
    store.repo.setKv(_sortKey, sort.name);
  }

  void _toggleView() {
    setState(() => _asList = !_asList);
    store.repo.setKv(_viewKey, _asList ? 'list' : 'grid');
  }

  @override
  void dispose() {
    store.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final repo = store.repo;
    final platforms = await repo.platforms(
      folderId: widget.folderId,
      favorite: _favorite,
      watched: _watched,
      tag: widget.tag,
    );
    // A filter whose last post was moved away would otherwise show nothing.
    if (_platform != null && !platforms.contains(_platform)) _platform = null;
    final posts = await repo.posts(
      folderId: widget.folderId,
      platform: _platform,
      favorite: _favorite,
      watched: _watched,
      tag: widget.tag,
    );
    if (mounted) {
      setState(() {
        _platforms = platforms;
        _posts = posts;
        _selected.retainAll(posts.map((p) => p.id));
      });
    }
  }

  void _toggle(Post post) =>
      setState(() => _selected.contains(post.id) ? _selected.remove(post.id) : _selected.add(post.id));

  /// Runs a bulk change on the selection, then leaves selection mode.
  Future<void> _bulk(Future<void> Function(List<String> ids) change, String done) async {
    final ids = _selected.toList();
    await store.mutate(() => change(ids));
    if (!mounted) return;
    setState(_selected.clear);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
  }

  Future<void> _moveSelected() async {
    final target = await pickFolder(context, store);
    if (target == null || !mounted) return;
    final moving = [
      for (final p in _posts ?? const <Post>[])
        if (_selected.contains(p.id)) p,
    ];
    setState(_selected.clear);
    await moveWithUndo(context, store, moving, target);
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    setState(_selected.clear);
    await deleteWithUndo(context, store, ids);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final folder = widget.folderId == null ? null : store.folderById(widget.folderId!);
    if (widget.folderId != null && folder == null) {
      // Deleted (here or on another device) while open.
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('This folder no longer exists')),
      );
    }
    final posts = _posts == null ? null : sortPosts(_posts!, _sort);
    final count = folder?.count ?? posts?.length ?? 0;
    final (String title, IconData icon) = widget.tag != null
        ? ('#${widget.tag}', Icons.tag_rounded)
        : widget.favoritesOnly
        ? ('Favorites', Icons.favorite_rounded)
        : widget.unwatchedOnly
        ? ('To watch', Icons.visibility_outlined)
        : (folder?.name ?? 'All posts', Icons.grid_view_rounded);

    final Widget avatar = folder != null
        ? FolderAvatar(emoji: folder.emoji, color: folder.color, size: 40)
        : Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, size: 20, color: scheme.onPrimaryContainer),
          );

    final AppBar appBar = _selecting
        ? AppBar(
            leading: IconButton(
              tooltip: 'Cancel selection',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => setState(_selected.clear),
            ),
            title: Text('${_selected.length} selected'),
            actions: [
              IconButton(tooltip: 'Move', icon: const Icon(Icons.drive_file_move_outline), onPressed: _moveSelected),
              IconButton(
                tooltip: 'Mark as watched',
                icon: const Icon(Icons.check_circle_outline_rounded),
                onPressed: () => _bulk((ids) => store.repo.setWatched(ids, true), 'Marked as watched'),
              ),
              IconButton(
                tooltip: 'Delete',
                icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
                onPressed: _deleteSelected,
              ),
              PopupMenuButton<String>(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                onSelected: (v) {
                  if (v == 'all') {
                    setState(() => _selected.addAll((posts ?? const <Post>[]).map((p) => p.id)));
                  } else {
                    _bulk((ids) => store.repo.setFavorites(ids, true), 'Added to favorites');
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'all', child: Text('Select all')),
                  PopupMenuItem(value: 'favorite', child: Text('Add to favorites')),
                ],
              ),
            ],
          )
        : AppBar(
            titleSpacing: 0,
            title: Row(
              children: [
                avatar,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(
                        '$count ${count == 1 ? 'post' : 'posts'}',
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              PopupMenuButton<PostSort>(
                tooltip: 'Sort',
                icon: const Icon(Icons.sort_rounded),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                onSelected: _setSort,
                itemBuilder: (_) => [
                  for (final s in PostSort.values)
                    CheckedPopupMenuItem(value: s, checked: s == _sort, child: Text(s.label)),
                ],
              ),
              IconButton(
                tooltip: _asList ? 'Show as grid' : 'Show as list',
                icon: Icon(_asList ? Icons.grid_view_rounded : Icons.view_agenda_outlined),
                onPressed: _toggleView,
              ),
              if (folder != null)
                PopupMenuButton<String>(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  onSelected: (v) async {
                    if (v == 'share') {
                      await shareFolderSheet(context, store, folder);
                    } else if (v == 'chat') {
                      await sendToChat(context, store, {
                        'type': 'folder',
                        'ownerId': store.auth.user?.id,
                        'folderId': folder.id,
                        'name': folder.name,
                        'emoji': folder.emoji,
                        'color': folder.color,
                      });
                    } else if (v == 'public') {
                      await togglePublicFlow(context, store, folder);
                    } else if (v == 'send') {
                      await sendFolder(context, store, folder);
                    } else if (v == 'edit') {
                      await editFolderFlow(context, store, folder);
                    } else if (await deleteFolderFlow(context, store, folder) && context.mounted) {
                      Navigator.pop(context);
                    }
                  },
                  itemBuilder: (_) => [
                    if (store.auth.hasAccount) ...const [
                      PopupMenuItem(value: 'share', child: Text('Share with friends')),
                      PopupMenuItem(value: 'chat', child: Text('Send in a chat')),
                    ],
                    if (store.auth.hasAccount && !folder.isUnsorted)
                      PopupMenuItem(
                        value: 'public',
                        child: Text(store.social.publicMine.containsKey(folder.id) ? 'Make private' : 'Make public…'),
                      ),
                    const PopupMenuItem(value: 'send', child: Text('Send as text')),
                    if (!folder.isUnsorted) ...const [
                      PopupMenuItem(value: 'edit', child: Text('Rename, emoji and color')),
                      PopupMenuItem(value: 'delete', child: Text('Delete folder')),
                    ],
                  ],
                ),
            ],
          );

    return PopScope(
      // Back leaves selection mode before it leaves the screen.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: Scaffold(
        appBar: appBar,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PlatformFilter(
              value: _platform,
              options: _platforms,
              onChanged: (p) {
                _platform = p;
                _load();
              },
            ),
            Expanded(
              child: posts == null
                  ? const SizedBox.shrink()
                  : posts.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          widget.favoritesOnly
                              ? 'No favorites yet. Open a post\'s details and tap the heart.'
                              : widget.unwatchedOnly
                              ? 'All caught up. Everything you saved has been opened.'
                              : 'No posts here yet. Share a video or post to Swoopsy to save it.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    )
                  : _asList && !_selecting
                  ? ListView.builder(
                      padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom),
                      itemCount: posts.length,
                      itemBuilder: (_, i) => PostCard(key: ValueKey(posts[i].id), store: store, post: posts[i]),
                    )
                  : LayoutBuilder(
                      builder: (context, box) {
                        // Two columns on phones, more on wide screens. Rows size to
                        // their content so a description can be expanded in place.
                        final columns = (box.maxWidth / 240).ceil().clamp(2, 6);
                        final rows = (posts.length / columns).ceil();
                        return ListView.builder(
                          padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom),
                          itemCount: rows,
                          itemBuilder: (_, r) => Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var c = 0; c < columns; c++) ...[
                                  if (c > 0) const SizedBox(width: 14),
                                  Expanded(
                                    child: r * columns + c < posts.length
                                        ? _tile(posts[r * columns + c])
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(Post post) => PostTile(
    key: ValueKey(post.id),
    store: store,
    post: post,
    selected: _selecting ? _selected.contains(post.id) : null,
    onSelect: () => _toggle(post),
  );
}
