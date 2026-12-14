import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/store.dart';
import '../../models.dart';
import '../../services/social.dart';
import '../dialogs.dart';
import '../theme.dart';
import '../widgets.dart';
import 'common.dart';
import 'friends_screen.dart';
import 'shared_screens.dart';

/// Public folders from everyone: browse, search and follow.
class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key, required this.store});
  final Store store;

  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  Store get store => widget.store;
  String _sort = 'new';
  String _query = '';
  List<ExploreFolder>? _folders;
  bool _more = false;
  bool _loadingMore = false;
  String? _error;
  Timer? _debounce;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    if (store.auth.hasAccount) unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    final mine = ++_seq;
    try {
      final (list, hasMore) = await store.social.explore(
        sort: _sort,
        query: _query,
        offset: more ? (_folders?.length ?? 0) : 0,
      );
      if (!mounted || mine != _seq) return;
      setState(() {
        _folders = more ? [...?_folders, ...list] : list;
        _more = hasMore;
        _error = null;
      });
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = e.toString());
    }
  }

  Future<void> _toggle(ExploreFolder f) async {
    final ok = await succeeded(context, () => store.social.follow(f.ownerId, f.folderId, !f.following));
    if (!ok || !mounted) return;
    setState(() {
      f.json['following'] = !f.following;
      f.json['followers'] = f.followers + (f.following ? 1 : -1);
    });
    toast(context, f.following ? 'Following ${f.name}. It shows on your Home.' : 'Unfollowed ${f.name}');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!store.auth.hasAccount) {
      return Scaffold(appBar: AppBar(title: const Text('Explore')), body: const NeedsAccount(what: 'Explore'));
    }
    final folders = _folders;
    return Scaffold(
      appBar: AppBar(title: const Text('Explore')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search collections or people'),
                onChanged: (v) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 300), () {
                    _query = v.trim();
                    unawaited(_load());
                  });
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'new', label: Text('New'), icon: Icon(Icons.schedule_rounded)),
                  ButtonSegment(value: 'popular', label: Text('Popular'), icon: Icon(Icons.local_fire_department_outlined)),
                ],
                selected: {_sort},
                onSelectionChanged: (s) {
                  setState(() => _sort = s.first);
                  unawaited(_load());
                },
              ),
            ),
            if (_error != null && folders == null)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    TextButton(onPressed: _load, child: const Text('Try again')),
                  ],
                ),
              )
            else if (folders == null)
              const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
            else if (folders.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  _query.isNotEmpty
                      ? 'Nothing matches. Try another word.'
                      : 'Nothing public yet. Make one of your folders public from its menu, and it shows up here for everyone.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              )
            else ...[
              for (final f in folders) _ExploreCard(store: store, folder: f, onToggle: () => _toggle(f)),
              if (_more)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: _loadingMore
                        ? const CircularProgressIndicator()
                        : TextButton(
                            onPressed: () async {
                              setState(() => _loadingMore = true);
                              await _load(more: true);
                              if (mounted) setState(() => _loadingMore = false);
                            },
                            child: const Text('Show more'),
                          ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ExploreCard extends StatelessWidget {
  const _ExploreCard({required this.store, required this.folder, required this.onToggle});
  final Store store;
  final ExploreFolder folder;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final f = folder;
    final theme = Theme.of(context);
    final covers = f.covers.take(3).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => SharedFolderScreen(store: store, ownerId: f.ownerId, folderId: f.folderId)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 120,
                child: covers.isEmpty
                    ? ColoredBox(
                        color: folderColor(f.color).withValues(alpha: 0.18),
                        child: Center(child: Text(f.emoji, style: const TextStyle(fontSize: 40))),
                      )
                    : Row(
                        children: [
                          for (final c in covers)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 2),
                                child: PostImage(url: c),
                              ),
                            ),
                        ],
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${f.emoji}  ${f.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              PersonAvatar(person: f.owner, size: 20),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  [
                                    f.owner.displayName,
                                    '${f.count} ${f.count == 1 ? 'post' : 'posts'}',
                                    if (f.followers > 0) '${f.followers} ${f.followers == 1 ? 'follower' : 'followers'}',
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (f.shared)
                      Text('Shared with you', style: theme.textTheme.bodySmall)
                    else if (f.following)
                      OutlinedButton.icon(onPressed: onToggle, icon: const Icon(Icons.check_rounded, size: 18), label: const Text('Following'))
                    else
                      FilledButton.icon(onPressed: onToggle, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Follow')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Makes a folder of yours public (in Explore for everyone) or private again.
Future<void> togglePublicFlow(BuildContext context, Store store, Folder folder) async {
  if (!store.auth.hasAccount) {
    toast(context, 'Sign in to make folders public');
    return;
  }
  final isPublic = store.social.publicMine.containsKey(folder.id);
  final followers = store.social.publicMine[folder.id] ?? 0;
  final ok = await confirm(
    context,
    title: isPublic ? 'Make "${folder.name}" private?' : 'Make "${folder.name}" public?',
    message: isPublic
        ? 'It disappears from Explore${followers > 0 ? ' and its $followers ${followers == 1 ? 'follower stops' : 'followers stop'} seeing it' : ''}. Friends you shared it with keep their access.'
        : 'Anyone with a Swoopsy account can find it in Explore, see its posts and follow it. Your notes on posts stay private, and you can make it private again at any time.',
    confirmLabel: isPublic ? 'Make private' : 'Make public',
    icon: isPublic ? Icons.lock_outline_rounded : Icons.public_rounded,
    destructive: isPublic,
  );
  if (!ok || !context.mounted) return;
  if (!isPublic) {
    // Others read the folder from the server, so it has to be there first.
    try {
      await store.sync.sync();
    } catch (_) {}
  }
  if (!context.mounted) return;
  final done = await succeeded(context, () => store.social.setPublic(folder.id, !isPublic));
  if (done && context.mounted) {
    toast(context, isPublic ? '${folder.name} is private again' : '${folder.name} is public. It shows in Explore.');
  }
}
