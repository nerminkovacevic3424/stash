import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/store.dart';
import '../../models.dart';
import '../../services/link_parser.dart';
import '../../services/social.dart';
import '../dialogs.dart';
import '../folder_screen.dart';
import '../widgets.dart';
import 'common.dart';

const _roleLabels = {'viewer': 'Can view', 'editor': 'Can add and remove'};

/// Who a folder of yours is shared with, and with what role.
Future<void> shareFolderSheet(BuildContext context, Store store, Folder folder) async {
  if (!store.auth.hasAccount) {
    toast(context, 'Sign in to share folders with friends');
    return;
  }
  // Friends read the folder from the server, so it has to be there first.
  unawaited(store.background());
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ShareSheet(store: store, folder: folder),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet({required this.store, required this.folder});
  final Store store;
  final Folder folder;
  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  Social get social => widget.store.social;
  List<Person>? _members;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final m = await guarded(context, () => social.folderMembers(widget.folder.id));
    if (mounted) setState(() => _members = m ?? const []);
  }

  Future<void> _set(String userId, String? role) async {
    setState(() => _busy = true);
    try {
      await widget.store.sync.sync();
    } catch (_) {}
    if (!mounted) return;
    final m = await guarded(context, () => social.setMember(widget.folder.id, userId, role));
    if (mounted)
      setState(() {
        if (m != null) _members = m;
        _busy = false;
      });
  }

  Future<void> _add() async {
    final members = _members ?? const [];
    final picked = await pickFriends(
      context,
      widget.store,
      title: 'Share "${widget.folder.name}"',
      confirm: 'Next',
      exclude: {for (final m in members) m.id},
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final role = await chooseOption<String>(
      context,
      title: 'What can they do?',
      options: const [
        Option('viewer', Icons.visibility_outlined, 'View', 'See the folder and save posts from it'),
        Option('editor', Icons.edit_outlined, 'Collaborate', 'Also add and remove links'),
      ],
    );
    if (role == null || !mounted) return;
    for (final p in picked) {
      await _set(p.id, role);
      if (!mounted) return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final members = _members;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: ListView(
        shrinkWrap: true,
        children: [
          SheetHeader(
            title: 'Share "${widget.folder.name}"',
            subtitle:
                'Friends see it in their app and on the web, and it updates as you add posts. Your notes stay private.',
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person_add_alt_1_rounded)),
            title: const Text('Add friends'),
            enabled: !_busy,
            onTap: _add,
          ),
          if (members == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (members.isEmpty)
            const Padding(padding: EdgeInsets.fromLTRB(20, 4, 20, 16), child: Text('Not shared with anyone yet.')),
          for (final m in members ?? const <Person>[])
            ListTile(
              leading: PersonAvatar(person: m),
              title: Text(m.displayName),
              subtitle: Text(_roleLabels[m.role] ?? ''),
              trailing: PopupMenuButton<String>(
                enabled: !_busy,
                onSelected: (v) => _set(m.id, v == 'remove' ? null : v),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(value: 'viewer', checked: m.role == 'viewer', child: const Text('Can view')),
                  CheckedPopupMenuItem(
                    value: 'editor',
                    checked: m.role == 'editor',
                    child: const Text('Can add and remove'),
                  ),
                  const PopupMenuItem(value: 'remove', child: Text('Stop sharing')),
                ],
              ),
            ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}

/// A friend's folder (or your own, opened from a chat).
class SharedFolderScreen extends StatefulWidget {
  const SharedFolderScreen({super.key, required this.store, required this.ownerId, required this.folderId});
  final Store store;
  final String ownerId;
  final String folderId;
  @override
  State<SharedFolderScreen> createState() => _SharedFolderScreenState();
}

class _SharedFolderScreenState extends State<SharedFolderScreen> {
  Store get store => widget.store;
  Social get social => store.social;
  SharedFolderView? _view;
  String? _error;
  StreamSubscription<SocialEvent>? _events;

  @override
  void initState() {
    super.initState();
    if (widget.ownerId == social.me) {
      // Your own folder: show it the usual way.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final f = store.folderById(widget.folderId);
        if (f == null) {
          setState(() => _error = 'This folder was deleted.');
          return;
        }
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => FolderScreen(store: store, folderId: f.id),
          ),
        );
      });
      return;
    }
    _events = social.events.listen((e) {
      if (e.type == 'shared' || e.type == 'hello') unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final v = await social.sharedPosts(widget.ownerId, widget.folderId);
      if (mounted)
        setState(() {
          _view = v;
          _error = null;
        });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _addLink() async {
    String? clip;
    try {
      clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {}
    if (!mounted) return;
    final text = await promptText(
      context,
      title: 'Add a link',
      message: 'Everyone in "${_view?.name}" will see it.',
      hint: 'https://…',
      initial: extractUrl(clip) ?? '',
      confirmLabel: 'Add',
      keyboardType: TextInputType.url,
    );
    if (text == null || !mounted) return;
    final raw = extractUrl(text);
    final link = raw == null ? null : canonicalize(raw);
    if (raw == null || link == null) {
      toast(context, 'That does not look like a link');
      return;
    }
    PostMeta? meta;
    try {
      meta = await store.api.metadata(raw);
    } catch (_) {}
    if (!mounted) return;
    final existing = await guarded(
      context,
      () => social.addToShared(widget.ownerId, widget.folderId, {
        'url': meta?.url ?? link.url,
        'source_url': raw,
        'platform': link.platform.name,
        'author': meta?.author ?? link.author,
        'author_name': meta?.authorName,
        'caption': meta?.caption,
        'thumbnail_url': meta?.thumbnailUrl,
      }),
    );
    if (existing == null || !mounted) return;
    toast(context, existing ? 'Already in this folder' : 'Added to ${_view?.name}');
    await _load();
  }

  Future<void> _leave() async {
    final v = _view;
    if (v == null) return;
    final ok = await confirm(
      context,
      title: 'Leave "${v.name}"?',
      message: '${v.owner.displayName} can share it with you again.',
      confirmLabel: 'Leave',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final done = await succeeded(context, () => social.leaveShared(widget.ownerId, widget.folderId));
    if (done && mounted) Navigator.of(context).pop();
  }

  Future<void> _follow(bool on) async {
    final done = await succeeded(context, () => social.follow(widget.ownerId, widget.folderId, on));
    if (!done || !mounted) return;
    toast(context, on ? 'Following. It shows on your Home.' : 'Unfollowed');
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final v = _view;
    final scheme = Theme.of(context).colorScheme;
    final editor = v?.role == 'editor';
    final public = v?.role == 'public';
    return Scaffold(
      appBar: AppBar(
        title: Text(v == null ? 'Shared folder' : '${v.emoji}  ${v.name}'),
        actions: [
          if (v != null && public)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: v.following
                  ? OutlinedButton.icon(
                      onPressed: () => _follow(false),
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('Following'),
                    )
                  : FilledButton.icon(
                      onPressed: () => _follow(true),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Follow'),
                    ),
            ),
          if (v != null && !public)
            PopupMenuButton<String>(
              onSelected: (_) => _leave(),
              itemBuilder: (_) => const [PopupMenuItem(value: 'leave', child: Text('Leave this folder'))],
            ),
        ],
      ),
      floatingActionButton: editor
          ? FloatingActionButton.extended(
              onPressed: _addLink,
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('Add a link'),
            )
          : null,
      body: v == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          TextButton(onPressed: _load, child: const Text('Try again')),
                        ],
                      ),
                    ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 96),
                children: [
                  ListTile(
                    leading: PersonAvatar(person: v.owner),
                    title: Text(public ? 'Public folder by ${v.owner.displayName}' : 'Shared by ${v.owner.displayName}'),
                    subtitle: Text(
                      editor
                          ? 'You can add and remove links'
                          : public
                          ? 'Follow it to see it on your Home'
                          : 'You can view and save posts',
                    ),
                  ),
                  if (v.posts.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'Nothing here yet.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  for (final p in v.posts)
                    _SharedPostTile(
                      store: store,
                      post: p,
                      editor: editor,
                      onRemove: () async {
                        final ok = await confirm(
                          context,
                          title: 'Remove this post?',
                          message: 'It is removed for everyone.',
                          confirmLabel: 'Remove',
                          destructive: true,
                        );
                        if (!ok || !context.mounted) return;
                        final r = await succeeded(
                          context,
                          () => social.removeFromShared(widget.ownerId, widget.folderId, p.id),
                        );
                        if (r) await _load();
                      },
                    ),
                ],
              ),
            ),
    );
  }
}

class _SharedPostTile extends StatelessWidget {
  const _SharedPostTile({required this.store, required this.post, required this.editor, required this.onRemove});
  final Store store;
  final SharedPost post;
  final bool editor;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final p = post;
    final scheme = Theme.of(context).colorScheme;
    final about = (p.s('ai_description') ?? p.s('caption') ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final by = p.addedBy;
    return InkWell(
      onTap: () => openUrl(context, p.url),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PostThumb(url: p.s('thumbnail_url'), platform: Platform2.parse(p.s('platform')), size: 72),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.s('author_name') ??
                        (p.s('author') != null ? '@${p.s('author')}' : Uri.tryParse(p.url)?.host ?? p.url),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (about.isNotEmpty) Text(about, maxLines: 3, overflow: TextOverflow.ellipsis),
                  if (by != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Added by ${by.displayName}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'save') {
                  saveCopyFlow(
                    context,
                    store,
                    url: p.url,
                    platform: p.s('platform'),
                    author: p.s('author'),
                    authorName: p.s('author_name'),
                    caption: p.s('caption'),
                    thumbnail: p.s('thumbnail_url'),
                  );
                } else if (v == 'open') {
                  openUrl(context, p.url);
                } else {
                  onRemove();
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'open', child: Text('Open')),
                const PopupMenuItem(value: 'save', child: Text('Save to my library')),
                if (editor) const PopupMenuItem(value: 'remove', child: Text('Remove from folder')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// "Shared with you" on the home screen.
class SharedWithMeStrip extends StatelessWidget {
  const SharedWithMeStrip({super.key, required this.store});
  final Store store;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.social,
    builder: (context, _) {
      final shared = store.social.shared;
      if (shared.isEmpty) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 10),
            child: Text('Shared with you', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          SizedBox(
            height: 96,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: shared.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final f = shared[i];
                return SizedBox(
                  width: 220,
                  child: Material(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(18),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SharedFolderScreen(store: store, ownerId: f.ownerId, folderId: f.folderId),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            FolderAvatar(emoji: f.emoji, color: f.color, size: 44),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    f.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w700),
                                  ),
                                  Text(
                                    '${f.owner.displayName} · ${f.count}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}
