import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/store.dart';
import 'folder_screen.dart';
import 'folder_sheets.dart';
import 'home_screen.dart';
import 'reorder_screen.dart';
import 'social/chats_screen.dart';
import 'social/common.dart';
import 'social/explore_screen.dart';
import 'social/profile_screen.dart';
import 'social/shared_screens.dart';
import 'wide_shell.dart';

/// The signed-in app on a phone: Home, Folders, Explore, Chats and Profile
/// along the bottom. Wide windows keep the sidebar instead.
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.store});
  final Store store;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tab = 0;

  /// When Back was last pressed on Home: a second press soon after leaves the app.
  DateTime? _backAt;

  /// Back on the main screen: other tabs go to Home first, like most phone
  /// apps; on Home it takes a second press to leave, so one slip does not close the app.
  void _onBack() {
    if (_tab != 0) return _select(0);
    final now = DateTime.now();
    if (_backAt != null && now.difference(_backAt!) < const Duration(seconds: 2)) {
      unawaited(SystemNavigator.pop());
      return;
    }
    _backAt = now;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Press back again to exit'), duration: Duration(seconds: 2), behavior: SnackBarBehavior.floating),
      );
  }

  /// Tabs are built the first time they are opened, then kept (scroll
  /// position and loaded lists survive switching).
  final _opened = <int>{0};

  Store get store => widget.store;

  Widget _screen(int i) => switch (i) {
    0 => HomeScreen(store: store),
    1 => FoldersScreen(store: store),
    2 => ExploreScreen(store: store),
    3 => ChatsScreen(store: store),
    _ => ProfileScreen(store: store, isTab: true),
  };

  void _select(int i) {
    if (i == _tab) return;
    setState(() {
      _tab = i;
      _opened.add(i);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width >= wideLayoutWidth) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _onBack();
        },
        child: HomeScreen(store: store),
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _tab,
          children: [
            for (var i = 0; i < 5; i++) _opened.contains(i) ? _screen(i) : const SizedBox.shrink(),
          ],
        ),
        bottomNavigationBar: ListenableBuilder(
          listenable: Listenable.merge([store.social, store.auth]),
          builder: (context, _) {
            final unread = store.social.unread;
            final requests = store.social.requests;
            Widget badge(int n, Widget icon) =>
                Badge(isLabelVisible: n > 0, label: Text(n > 99 ? '99+' : '$n'), child: icon);
            final me = store.auth.hasAccount ? MyAvatar(store: store, size: 26) : const Icon(Icons.person_outline_rounded);
            return NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: _select,
              height: 66,
              labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              destinations: [
                const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
                const NavigationDestination(
                  icon: Icon(Icons.folder_outlined),
                  selectedIcon: Icon(Icons.folder_rounded),
                  label: 'Folders',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.explore_outlined),
                  selectedIcon: Icon(Icons.explore_rounded),
                  label: 'Explore',
                ),
                NavigationDestination(
                  icon: badge(unread, const Icon(Icons.chat_bubble_outline_rounded)),
                  selectedIcon: badge(unread, const Icon(Icons.chat_bubble_rounded)),
                  label: 'Chats',
                ),
                NavigationDestination(
                  icon: badge(requests, me),
                  selectedIcon: badge(
                    requests,
                    DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2),
                      ),
                      child: Padding(padding: const EdgeInsets.all(1), child: me),
                    ),
                  ),
                  label: 'Profile',
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Every folder at once, plus what friends share with you.
class FoldersScreen extends StatelessWidget {
  const FoldersScreen({super.key, required this.store});
  final Store store;

  void _push(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, store.social]),
    builder: (context, _) {
      final folders = [
        for (final f in store.folders)
          if (!f.isUnsorted || f.count > 0) f,
      ];
      final mine = folders.where((f) => !f.isUnsorted).length;
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Text('Folders  ·  $mine'),
          actions: [
            if (mine > 1)
              IconButton(
                tooltip: 'Reorder folders',
                icon: const Icon(Icons.swap_vert_rounded),
                onPressed: () => _push(context, ReorderScreen(store: store)),
              ),
            IconButton(
              tooltip: 'New folder',
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: () => createFolderFlow(context, store),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: () async {
            await store.reload();
            await store.background();
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 220,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.92,
                  ),
                  itemCount: folders.length + 1,
                  itemBuilder: (context, i) {
                    if (i == folders.length) return NewFolderTile(onTap: () => createFolderFlow(context, store));
                    final f = folders[i];
                    return FolderTile(
                      folder: f,
                      badge: store.social.publicMine.containsKey(f.id)
                          ? Icons.public_rounded
                          : (store.social.sharedByMe[f.id] ?? 0) > 0
                          ? Icons.people_outline_rounded
                          : null,
                      onTap: () => _push(context, FolderScreen(store: store, folderId: f.id)),
                      onLongPress: () => folderActions(context, store, f),
                    );
                  },
                ),
              ),
              SliverToBoxAdapter(child: SharedWithMeStrip(store: store)),
              SliverToBoxAdapter(child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom)),
            ],
          ),
        ),
      );
    },
  );
}
