import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../data/store.dart';
import '../models.dart';
import 'account_screen.dart';
import 'backup_screen.dart';
import 'folder_screen.dart';
import 'folder_sheets.dart';
import 'home_screen.dart';
import 'logo.dart';
import 'qr_scan_screen.dart';
import 'search_screen.dart';
import 'tidy_screen.dart';
import 'social/chats_screen.dart';
import 'social/friends_screen.dart';
import 'social/shared_screens.dart';
import 'social/explore_screen.dart';

/// From this window width up, the app shows a sidebar beside its screens.
const wideLayoutWidth = 1000.0;

/// Desktop and tablet layout: a sidebar with the folders and views on the
/// left, and the screens on the right.
///
/// The sidebar sits outside the app's navigator, so it stays put while
/// screens are opened beside it; it opens them through [navigator].
class WideShell extends StatefulWidget {
  const WideShell({super.key, required this.store, required this.navigator, required this.child});
  final Store store;
  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  @override
  State<WideShell> createState() => _WideShellState();
}

class _WideShellState extends State<WideShell> {
  /// Which sidebar entry is showing; null for the home screen.
  String? _current;

  Store get store => widget.store;

  void _open(String key, Widget Function() screen) {
    final nav = widget.navigator.currentState;
    if (nav == null) return;
    setState(() => _current = key);
    nav.popUntil((r) => r.isFirst);
    if (key != 'home') {
      nav.push(_SidebarRoute(builder: (_) => screen(), onPopped: _onPopped));
    }
  }

  void _onPopped() {
    final nav = widget.navigator.currentState;
    // Back on the home screen once nothing opened from here is left.
    if (mounted && (nav == null || !nav.canPop())) setState(() => _current = 'home');
  }

  BuildContext? get _navContext => widget.navigator.currentContext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 280,
          child: Material(
            color: scheme.surfaceContainerLow,
            child: ListenableBuilder(
              listenable: Listenable.merge([store, store.social]),
              builder: (context, _) => SidebarMenu(
                store: store,
                current: _current ?? 'home',
                onOpen: _open,
                actionContext: () => _navContext,
              ),
            ),
          ),
        ),
        VerticalDivider(width: 1, thickness: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
        Expanded(child: widget.child),
      ],
    );
  }

}

/// The app's menu: views, chats, shared folders and your folders. The
/// sidebar on wide windows, and the ☰ drawer on phones (as on the website).
class SidebarMenu extends StatelessWidget {
  const SidebarMenu({
    super.key,
    required this.store,
    required this.current,
    required this.onOpen,
    required this.actionContext,
  });
  final Store store;

  /// Which entry is showing ('home', 'folder:<id>', …).
  final String current;

  /// Opens a screen; `key` says which entry was picked.
  final void Function(String key, Widget Function() screen) onOpen;

  /// Where dialogs (add a link, new folder) open.
  final BuildContext? Function() actionContext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final folders = [
      for (final f in store.folders)
        if (!f.isUnsorted || f.count > 0) f,
    ];

    Widget item(String key, IconData icon, String label, Widget Function() screen, {int? count, Color? color}) =>
        _SidebarItem(
          selected: current == key,
          leading: Icon(icon, size: 20, color: color ?? scheme.onSurfaceVariant),
          label: label,
          count: count,
          onTap: () => onOpen(key, screen),
        );

    return SafeArea(
      right: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Row(
              children: [
                const StashLogo(size: 34),
                const SizedBox(width: 12),
                Text(
                  'Swoopsy',
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
              onPressed: () {
                final c = actionContext();
                if (c != null) addLinkFlow(c, store);
              },
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('Add a link'),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                item('home', Icons.home_outlined, 'Home', () => const SizedBox()),
                item('search', Icons.search_rounded, 'Search', () => SearchScreen(store: store)),
                item('all', Icons.grid_view_rounded, 'All posts', () => FolderScreen(store: store), count: store.total),
                item(
                  'watch',
                  Icons.visibility_outlined,
                  'To watch',
                  () => FolderScreen(store: store, unwatchedOnly: true),
                  count: store.unwatched,
                  color: const Color(0xFFF76B15),
                ),
                item(
                  'fav',
                  Icons.favorite_rounded,
                  'Favorites',
                  () => FolderScreen(store: store, favoritesOnly: true),
                  count: store.favorites,
                  color: const Color(0xFFE5484D),
                ),
                if (store.auth.hasAccount) ...[
                  item(
                    'chats',
                    Icons.chat_bubble_outline_rounded,
                    'Chats',
                    () => ChatsScreen(store: store),
                    count: store.social.unread > 0 ? store.social.unread : null,
                  ),
                  item(
                    'friends',
                    Icons.people_outline_rounded,
                    'Friends',
                    () => FriendsScreen(store: store),
                    count: store.social.requests > 0 ? store.social.requests : null,
                  ),
                  item('explore', Icons.explore_outlined, 'Explore', () => ExploreScreen(store: store)),
                  if (!kIsWeb)
                    _SidebarItem(
                      selected: false,
                      leading: Icon(Icons.qr_code_scanner_rounded, size: 20, color: scheme.onSurfaceVariant),
                      label: 'Scan QR code',
                      onTap: () {
                        final c = actionContext();
                        if (c != null) Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => QrScanScreen(store: store)));
                      },
                    ),
                ],
                if (store.social.shared.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 20, 4, 6),
                    child: Text(
                      'Shared with you',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  for (final f in store.social.shared)
                    _SidebarItem(
                      selected: current == 'shared:${f.ownerId}/${f.folderId}',
                      leading: SizedBox(width: 20, child: Text(f.emoji, style: const TextStyle(fontSize: 16))),
                      label: f.name,
                      count: f.count,
                      onTap: () => onOpen(
                        'shared:${f.ownerId}/${f.folderId}',
                        () => SharedFolderScreen(store: store, ownerId: f.ownerId, folderId: f.folderId),
                      ),
                    ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 20, 4, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Folders',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () async {
                          final c = actionContext();
                          if (c == null) return;
                          final folder = await createFolderFlow(c, store);
                          if (folder != null) _openFolder(folder);
                        },
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('New'),
                      ),
                    ],
                  ),
                ),
                for (final f in folders)
                  _SidebarItem(
                    selected: current == 'folder:${f.id}',
                    leading: SizedBox(width: 20, child: Text(f.emoji, style: const TextStyle(fontSize: 16))),
                    label: f.name,
                    count: f.count,
                    onTap: () => _openFolder(f),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              children: [
                item('tidy', Icons.auto_awesome_outlined, 'Tidy up with AI', () => TidyScreen(store: store)),
                item('backup', Icons.save_alt_rounded, 'Backup and restore', () => BackupScreen(store: store)),
                item('settings', Icons.settings_outlined, 'Settings', () => AccountScreen(store: store)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openFolder(Folder f) => onOpen('folder:${f.id}', () => FolderScreen(store: store, folderId: f.id));
}


class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.selected,
    required this.leading,
    required this.label,
    required this.onTap,
    this.count,
  });
  final bool selected;
  final Widget leading;
  final String label;
  final int? count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Material(
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  leading,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? scheme.onSecondaryContainer : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (count != null)
                    Text('$count', style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A screen opened from the sidebar: it appears without a slide (the sidebar
/// already says where you are) and tells the sidebar when it closes.
class _SidebarRoute extends PageRouteBuilder<void> {
  _SidebarRoute({required WidgetBuilder builder, required this.onPopped})
    : super(
        pageBuilder: (context, _, _) => builder(context),
        transitionDuration: const Duration(milliseconds: 120),
        reverseTransitionDuration: const Duration(milliseconds: 120),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
      );

  final VoidCallback onPopped;

  @override
  void didComplete(void result) {
    super.didComplete(result);
    WidgetsBinding.instance.addPostFrameCallback((_) => onPopped());
  }
}
