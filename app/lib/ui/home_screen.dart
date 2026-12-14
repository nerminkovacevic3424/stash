import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/samples.dart';
import '../data/store.dart';
import '../models.dart';
import '../services/link_parser.dart';
import '../share/share_sheet.dart';
import 'clipboard_offer.dart';
import 'dialogs.dart';
import 'folder_screen.dart';
import 'folder_sheets.dart';
import 'post_details.dart';
import 'post_card.dart';
import 'reorder_screen.dart';
import 'search_screen.dart';
import 'surprise.dart';
import 'theme.dart';
import 'widgets.dart';
import 'wide_shell.dart';
import '../services/social.dart' show inviteCodeIn;
import 'social/chats_screen.dart';
import 'social/friends_screen.dart';
import 'social/shared_screens.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.store});
  final Store store;

  void _push(BuildContext context, Widget screen) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _folderActions(BuildContext context, Folder folder) async {
    if (folder.isUnsorted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              title: '${folder.emoji}  ${folder.name}',
              subtitle: '${folder.count} ${folder.count == 1 ? 'post' : 'posts'}',
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename, emoji and color'),
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.swap_vert_rounded),
              title: const Text('Reorder folders'),
              onTap: () => Navigator.pop(context, 'reorder'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
              title: Text('Delete folder', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case 'edit':
        await editFolderFlow(context, store, folder);
      case 'reorder':
        _push(context, ReorderScreen(store: store));
      case 'delete':
        await deleteFolderFlow(context, store, folder);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final folders = store.folders;
        final total = folders.fold<int>(0, (n, f) => n + f.count);
        // Unsorted only earns a tile once something is in it.
        final visible = [
          for (final f in folders)
            if (!f.isUnsorted || f.count > 0) f,
        ];
        final empty = total == 0 && visible.isEmpty;

        final wide = MediaQuery.sizeOf(context).width >= wideLayoutWidth;
        final hour = DateTime.now().hour;
        final greeting = hour < 5
            ? 'Good evening'
            : hour < 12
            ? 'Good morning'
            : hour < 18
            ? 'Good afternoon'
            : 'Good evening';
        final first = (store.auth.user?.name ?? '').trim().split(RegExp(r'\s+')).first;
        final folderCount = folders.where((f) => !f.isUnsorted).length;

        return Scaffold(
          // Phones get the website's ☰ menu; wide windows have the sidebar.
          drawer: wide ? null : AppDrawer(store: store, host: context),
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: () async {
                await store.reload();
                await store.background();
              },
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                      child: Row(
                        children: [
                          if (!wide)
                            Builder(
                              builder: (context) => ListenableBuilder(
                                listenable: store.social,
                                builder: (context, _) => IconButton(
                                  tooltip: 'Menu',
                                  icon: Badge(
                                    isLabelVisible: store.social.requests > 0,
                                    smallSize: 8,
                                    child: const Icon(Icons.menu_rounded),
                                  ),
                                  onPressed: () => Scaffold.of(context).openDrawer(),
                                ),
                              ),
                            )
                          else
                            const SizedBox(width: 16),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  first.isEmpty ? greeting : '$greeting, $first',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.headlineSmall,
                                ),
                                Text(
                                  empty
                                      ? 'Save videos and posts from any app'
                                      : '$total ${total == 1 ? 'post' : 'posts'} in $folderCount ${folderCount == 1 ? 'folder' : 'folders'}',
                                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Search',
                            icon: const Icon(Icons.search_rounded),
                            onPressed: () => _push(context, SearchScreen(store: store)),
                          ),
                          if (store.auth.hasAccount)
                            ListenableBuilder(
                              listenable: store.social,
                              builder: (context, _) => IconButton(
                                tooltip: 'Chats',
                                icon: Badge(
                                  isLabelVisible: store.social.unread > 0,
                                  label: Text('${store.social.unread}'),
                                  child: const Icon(Icons.chat_bubble_outline_rounded),
                                ),
                                onPressed: () => _push(context, ChatsScreen(store: store)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: _PasteBox(onTap: () => addLinkFlow(context, store)),
                    ),
                  ),
                  SliverToBoxAdapter(child: ClipboardOffer(store: store)),
                  if (store.samples > 0)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: _ExamplesBanner(
                          onRemove: () async {
                            await store.mutate(() => removeSamples(store.repo));
                          },
                        ),
                      ),
                    ),
                  if (!empty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Row(
                          children: [
                            Expanded(
                              child: _QuickTile(
                                label: 'All posts',
                                count: store.total,
                                onTap: () => _push(context, FolderScreen(store: store)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _QuickTile(
                                label: 'To watch',
                                count: store.unwatched,
                                onTap: () => _push(context, FolderScreen(store: store, unwatchedOnly: true)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _QuickTile(
                                label: 'Favorites',
                                count: store.favorites,
                                onTap: () => _push(context, FolderScreen(store: store, favoritesOnly: true)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (!empty && store.unwatched > 0)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: _SurpriseCard(count: store.unwatched, onTap: () => surpriseMe(context, store)),
                      ),
                    ),
                  if (empty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _EmptyState(
                        onCreate: () => createFolderFlow(context, store),
                        onAddLink: () => addLinkFlow(context, store),
                        onExamples: () => store.mutate(() => addSamples(store.repo)),
                      ),
                    )
                  else ...[
                    SliverToBoxAdapter(
                      child: _SectionHeader(
                        'Folders',
                        trailing: TextButton.icon(
                          style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
                          onPressed: () => createFolderFlow(context, store),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('New folder'),
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverGrid.builder(
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 220,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.92,
                        ),
                        itemCount: visible.length + 1,
                        itemBuilder: (context, i) => i == visible.length
                            ? _NewFolderTile(onTap: () => createFolderFlow(context, store))
                            : _FolderTile(
                                folder: visible[i],
                                onTap: () => _push(context, FolderScreen(store: store, folderId: visible[i].id)),
                                onLongPress: () => _folderActions(context, visible[i]),
                              ),
                      ),
                    ),
                    SliverToBoxAdapter(child: SharedWithMeStrip(store: store)),
                    if (store.tags.isNotEmpty) ...[
                      const SliverToBoxAdapter(child: _SectionHeader('Topics')),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final tag in store.tags.take(12))
                                _TopicChip(
                                  tag: tag.key,
                                  count: tag.value,
                                  onTap: () => _push(context, FolderScreen(store: store, tag: tag.key)),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (store.recent.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: _SectionHeader(
                          'Recently saved',
                          trailing: TextButton(
                            onPressed: () => _push(context, FolderScreen(store: store)),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [Text('See all'), SizedBox(width: 4), Icon(Icons.arrow_forward_rounded, size: 16)],
                            ),
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: 178,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: store.recent.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 10),
                            itemBuilder: (context, i) => _RecentTile(store: store, post: store.recent[i]),
                          ),
                        ),
                      ),
                    ],
                    SliverToBoxAdapter(child: SizedBox(height: 32 + MediaQuery.paddingOf(context).bottom)),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Paste a link (the clipboard is offered if it holds one) and file it with
/// the same sheet the share menu uses.
Future<void> addLinkFlow(BuildContext context, Store store) async {
  String? clip;
  try {
    clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  } catch (_) {}
  if (!context.mounted) return;
  final text = await promptText(
    context,
    title: 'Add a link',
    message: 'Paste a video or post link. A folder someone sent you from Swoopsy works too.',
    hint: 'https://…',
    initial: extractUrl(clip) ?? '',
    confirmLabel: 'Continue',
    maxLines: 4,
    keyboardType: TextInputType.url,
  );
  if (text == null || !context.mounted) return;
  // A friend's invite link: ask to be friends instead of saving it.
  final invite = inviteCodeIn(text);
  if (invite != null && store.auth.hasAccount) {
    await acceptInvite(context, store, invite);
    return;
  }
  if (extractUrl(text) == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That does not look like a link')));
    return;
  }
  await saveLinkText(context, store, text);
}

/// Opens the save sheet (the same one the share menu uses) for [text], which
/// holds a link or a folder someone sent.
Future<void> saveLinkText(BuildContext context, Store store, String text) async {
  await Navigator.push(
    context,
    PageRouteBuilder<void>(
      opaque: false,
      pageBuilder: (routeContext, _, _) => ShareSheet(
        repo: store.repo,
        api: store.api,
        sharedText: text,
        onClose: () => Navigator.of(routeContext).pop(),
      ),
    ),
  );
  await store.reload();
  unawaited(store.background());
}

/// The website's gradient "Pick something to watch for me" card.
class _SurpriseCard extends StatelessWidget {
  const _SurpriseCard({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: 'Pick something to watch for me',
      child: Material(
        borderRadius: BorderRadius.circular(radiusLg),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(colors: [Color(0xFF7C7CF0), Color(0xFF9B59D0)]),
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
              child: Row(
                children: [
                  const Icon(Icons.shuffle_rounded, color: Colors.white),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pick something to watch for me',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                        Text(
                          '$count ${count == 1 ? 'post' : 'posts'} waiting to be watched',
                          style: theme.textTheme.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.85)),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A number with a label, in a bordered card (All posts, To watch, Favorites).
class _QuickTile extends StatelessWidget {
  const _QuickTile({required this.label, required this.count, required this.onTap});
  final String label;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    return Semantics(
      button: true,
      label: '$label, $count',
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: p.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$count', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: p.text2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Paste a link to save it…", the website's dashed box at the top of Home.
class _PasteBox extends StatelessWidget {
  const _PasteBox({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: 'Add a link',
      child: CustomPaint(
        painter: _DashedBorder(color: p.borderStrong, radius: radiusLg),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(radiusLg),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(10)),
                    child: Icon(Icons.add_rounded, color: scheme.onPrimary),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text('Paste a link to save it…', style: TextStyle(fontSize: 15, color: p.text3)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dashed rounded outline, like the website's `border: 1px dashed`.
class _DashedBorder extends CustomPainter {
  _DashedBorder({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(0.5), Radius.circular(radius)));
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 9) {
        canvas.drawPath(metric.extractPath(d, d + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color || old.radius != radius;
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 24, 8, 8),
    child: SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(
            child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}

/// "#pasta 1", a rounded tag chip.
class _TopicChip extends StatelessWidget {
  const _TopicChip({required this.tag, required this.count, required this.onTap});
  final String tag;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: p.surface,
      shape: StadiumBorder(side: BorderSide(color: p.border)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '#$tag', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text)),
                TextSpan(text: '  $count', style: TextStyle(fontSize: 11.5, color: p.text3)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.store, required this.post});
  final Store store;
  final Post post;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    return Semantics(
      button: true,
      label: postTitle(post),
      child: SizedBox(
        width: 150,
        child: Material(
          color: p.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: p.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => openPost(context, store, post),
            onLongPress: () => showPostDetails(context, store, post),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 10,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      PostImage(url: post.thumbnailUrl, platform: post.platform),
                      Positioned(left: 6, top: 6, child: PlatformBadge(post.platform, size: 20)),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                  child: Text(
                    postTitle(post),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: p.text, height: 1.3),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A folder as the website shows it: a bordered card with the newest
/// thumbnails on top, the emoji badge, the name and the count.
class _FolderTile extends StatelessWidget {
  const _FolderTile({required this.folder, required this.onTap, required this.onLongPress});
  final Folder folder;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    return Semantics(
      button: true,
      label: '${folder.name}, ${folder.count} posts',
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusLg), side: BorderSide(color: p.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  fit: StackFit.expand,
                  children: [
                    _Cover(folder: folder),
                    if (folder.covers.isNotEmpty)
                      Positioned(
                        left: 10,
                        bottom: -14,
                        child: Container(
                          width: 30,
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: p.border),
                          ),
                          child: Text(folder.emoji, style: const TextStyle(fontSize: 15)),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(12, folder.covers.isNotEmpty ? 20 : 10, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      '${folder.count} ${folder.count == 1 ? 'post' : 'posts'}',
                      style: theme.textTheme.bodySmall?.copyWith(color: p.text3),
                    ),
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

/// The dashed "New folder" tile at the end of the grid.
class _NewFolderTile extends StatelessWidget {
  const _NewFolderTile({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return CustomPaint(
      painter: _DashedBorder(color: p.border, radius: radiusLg),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(radiusLg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.create_new_folder_outlined, color: p.text3, size: 26),
              const SizedBox(height: 10),
              Text('New folder', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.text2)),
            ],
          ),
        ),
      ),
    );
  }
}

/// The ☰ menu on phones: the same entries as the website's sidebar.
class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key, required this.store, required this.host});
  final Store store;

  /// The Home screen's context: screens and dialogs open from there, since
  /// the drawer closes first.
  final BuildContext host;

  // Safe to call twice (a new folder opens after its dialog closed the menu).
  static void _close(BuildContext context) {
    if (context.mounted) Scaffold.maybeOf(context)?.closeDrawer();
  }

  @override
  Widget build(BuildContext context) => Drawer(
    child: ListenableBuilder(
      listenable: Listenable.merge([store, store.social]),
      builder: (context, _) => SidebarMenu(
        store: store,
        current: 'home',
        onOpen: (key, screen) {
          _close(context);
          if (key == 'home' || !host.mounted) return;
          Navigator.push(host, MaterialPageRoute<void>(builder: (_) => screen()));
        },
        actionContext: () {
          // Add a link / New folder: close the menu, then ask on Home.
          _close(context);
          return host.mounted ? host : null;
        },
      ),
    ),
  );
}

/// Collage of the folder's newest thumbnails; the emoji on its color when empty.
class _Cover extends StatelessWidget {
  const _Cover({required this.folder});
  final Folder folder;

  @override
  Widget build(BuildContext context) {
    final covers = folder.covers;
    final tint = folderColor(folder.color);
    if (covers.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [tint.withValues(alpha: 0.28), tint.withValues(alpha: 0.12)],
          ),
        ),
        child: Center(child: Text(folder.emoji, style: const TextStyle(fontSize: 46))),
      );
    }
    const gap = 3.0;
    Widget img(int i) => PostImage(url: covers[i], iconSize: 22);
    if (covers.length == 1) return img(0);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 3, child: img(0)),
        const SizedBox(width: gap),
        Expanded(
          flex: 2,
          child: covers.length == 2
              ? img(1)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: img(1)),
                    const SizedBox(height: gap),
                    Expanded(child: img(2)),
                  ],
                ),
        ),
      ],
    );
  }
}

/// Says that the library holds example posts, with a way to clear them.
class _ExamplesBanner extends StatelessWidget {
  const _ExamplesBanner({required this.onRemove});
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(Icons.lightbulb_outline_rounded, color: scheme.onTertiaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'These are examples to show you around. Tap one to open it, or hold it for details.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onTertiaryContainer),
              ),
            ),
            TextButton(onPressed: onRemove, child: const Text('Remove')),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onCreate, required this.onAddLink, required this.onExamples});
  final VoidCallback onCreate;
  final VoidCallback onAddLink;
  final VoidCallback onExamples;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget step(String n, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: scheme.primaryContainer, shape: BoxShape.circle),
            child: Text(
              n,
              style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 48, 20, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Save your first post', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 20),
          // In a browser there is no share menu; links are pasted in.
          if (kIsWeb) ...[
            step('1', 'Copy the link of a video or post'),
            step('2', 'Choose Add a link and paste it'),
            step('3', 'Save. Swoopsy picks the folder'),
            const SizedBox(height: 12),
            FilledButton.icon(style: fullWidthButton, 
              onPressed: onAddLink,
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('Add a link'),
            ),
          ] else ...[
            step('1', 'Open a video in Instagram, TikTok, YouTube or Facebook'),
            step('2', 'Tap Share, then choose Swoopsy'),
            step('3', 'Tap Save. Swoopsy picks the folder'),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(style: fullWidthButton, 
              onPressed: onCreate,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Create a folder'),
            ),
          ],
          const SizedBox(height: 8),
          TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: onExamples,
            icon: const Icon(Icons.auto_awesome_outlined),
            label: const Text('Show me with a few examples'),
          ),
        ],
      ),
    );
  }
}
