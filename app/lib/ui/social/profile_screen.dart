import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../data/store.dart';
import '../../services/auth.dart';
import '../../services/social.dart';
import '../account_screen.dart';
import '../backup_screen.dart';
import '../dialogs.dart';
import '../folder_screen.dart';
import '../home_screen.dart';
import '../qr_scan_screen.dart';
import '../theme.dart';
import '../tidy_screen.dart';
import '../widgets.dart';
import 'chats_screen.dart';
import 'common.dart';
import 'friends_screen.dart';
import 'shared_screens.dart';

/// Anyone's profile as a full page. Without [userId] it is your own; with
/// [isTab] it is the bottom bar's Profile tab (no back arrow).
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.store, this.userId, this.isTab = false});
  final Store store;
  final String? userId;
  final bool isTab;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Profile? _profile;
  String? _error;
  bool _publicTab = true;

  Store get store => widget.store;
  String get _id => widget.userId ?? store.social.me;
  bool get _self => _id == store.social.me;

  @override
  void initState() {
    super.initState();
    store.auth.addListener(_onAuth);
    unawaited(_load());
  }

  @override
  void dispose() {
    store.auth.removeListener(_onAuth);
    super.dispose();
  }

  // Your own name, photo and bio show as soon as they are saved.
  void _onAuth() {
    if (mounted && _self) setState(() {});
  }

  Future<void> _load() async {
    if (!store.auth.hasAccount || _id.isEmpty) return;
    try {
      final p = await store.social.profile(_id);
      if (mounted) {
        setState(() {
          _profile = p;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e is SocialError ? e.message : 'Couldn\'t load this profile. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _self ? 'Profile' : (_profile == null ? '' : personName(_profile!.person));
    Widget body;
    if (!store.auth.hasAccount) {
      body = const NeedsAccount(what: 'your profile');
    } else if (_error != null) {
      final gone = _error!.toLowerCase().contains('not found');
      body = _Message(
        icon: gone ? Icons.person_off_outlined : Icons.cloud_off_rounded,
        title: gone ? 'This person was not found' : 'Profile is not available',
        text: gone ? 'The account may have been deleted.' : _error!,
        onRetry: gone ? null : () => unawaited(_load()),
      );
    } else if (_profile == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = RefreshIndicator(
        onRefresh: () async {
          await _load();
          if (_self) await store.auth.refresh();
        },
        child: ListenableBuilder(
          listenable: Listenable.merge([store, store.social]),
          builder: (context, _) => _self ? _own(context, _profile!) : _other(context, _profile!),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.isTab,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_self && store.auth.hasAccount)
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => _push(context, AccountScreen(store: store)),
            ),
        ],
      ),
      body: body,
    );
  }

  void _push(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  // ---- your own ----

  Widget _own(BuildContext context, Profile profile) {
    final user = store.auth.user!;
    final scheme = Theme.of(context).colorScheme;
    final mine = [for (final f in store.folders) if (!f.isUnsorted) f];
    final followers = profile.folders.fold<int>(0, (n, f) => n + f.followers);
    final me = Person(id: user.id, name: user.name, username: user.username, avatar: Person.photoUrl(user.avatar));
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        _Hero(
          person: me,
          bio: user.bio,
          joinedAt: profile.joinedAt,
          avatarBadge: Semantics(
            button: true,
            label: user.avatar == null ? 'Add a profile photo' : 'Change profile photo',
            child: Material(
              color: scheme.primary,
              shape: CircleBorder(side: BorderSide(color: scheme.surface, width: 3)),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => changeProfilePhoto(context, store),
                child: Padding(
                  padding: const EdgeInsets.all(7),
                  child: Icon(Icons.photo_camera_rounded, size: 18, color: scheme.onPrimary),
                ),
              ),
            ),
          ),
          extra: [
            if (user.bio.isEmpty)
              TextButton.icon(
                onPressed: () => editProfile(context, store),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add a bio'),
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => editProfile(context, store),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit profile'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _copyLink(context, user.id),
                    icon: const Icon(Icons.link_rounded, size: 18),
                    label: const Text('Share'),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        _Stats(
          items: [
            (store.total, store.total == 1 ? 'post' : 'posts', () => _push(context, FolderScreen(store: store))),
            (mine.length, mine.length == 1 ? 'folder' : 'folders', null),
            (profile.friends, profile.friends == 1 ? 'friend' : 'friends', () => _push(context, FriendsScreen(store: store))),
            (followers, followers == 1 ? 'follower' : 'followers', null),
          ],
        ),
        const SizedBox(height: 18),
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: true, icon: const Icon(Icons.public_rounded, size: 18), label: Text('Public  ${profile.folders.length}')),
            ButtonSegment(value: false, icon: const Icon(Icons.lock_outline_rounded, size: 18), label: Text('All folders  ${mine.length}')),
          ],
          selected: {_publicTab},
          onSelectionChanged: (v) => setState(() => _publicTab = v.first),
        ),
        const SizedBox(height: 14),
        if (_publicTab)
          profile.folders.isEmpty
              ? const _Message(
                  icon: Icons.public_rounded,
                  title: 'Nothing public yet',
                  text: 'Open one of your folders, tap ⋯ and choose “Make public”. People see it here and in Explore.',
                  compact: true,
                )
              : _Grid(
                  children: [
                    for (final f in profile.folders)
                      _PublicFolderTile(
                        folder: f,
                        onTap: () => _push(context, FolderScreen(store: store, folderId: f.id)),
                      ),
                  ],
                )
        else ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Only you see folders without the globe. Public ones show on your profile and in Explore.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          _Grid(
            children: [
              for (final f in mine)
                FolderTile(
                  folder: f,
                  badge: store.social.publicMine.containsKey(f.id) ? Icons.public_rounded : null,
                  onTap: () => _push(context, FolderScreen(store: store, folderId: f.id)),
                  onLongPress: () => folderActions(context, store, f),
                ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        _Links(
          items: [
            (Icons.people_outline_rounded, 'Friends', store.social.requests, () => _push(context, FriendsScreen(store: store))),
            (Icons.favorite_border_rounded, 'Favorites', 0, () => _push(context, FolderScreen(store: store, favoritesOnly: true))),
            (Icons.visibility_outlined, 'To watch', 0, () => _push(context, FolderScreen(store: store, unwatchedOnly: true))),
            (Icons.auto_awesome_outlined, 'Tidy up with AI', 0, () => _push(context, TidyScreen(store: store))),
            (Icons.save_alt_rounded, 'Backup and restore', 0, () => _push(context, BackupScreen(store: store))),
            if (!kIsWeb) (Icons.qr_code_scanner_rounded, 'Sign in on a computer', 0, () => _push(context, QrScanScreen(store: store))),
            (Icons.settings_outlined, 'Settings', 0, () => _push(context, AccountScreen(store: store))),
          ],
        ),
      ],
    );
  }

  // ---- someone else ----

  Widget _other(BuildContext context, Profile profile) {
    final person = profile.person;
    // The friends list knows about requests made since the page opened.
    final state = store.social.loaded ? store.social.stateOf(person.id) : profile.state;
    final followers = profile.folders.fold<int>(0, (n, f) => n + f.followers);
    final first = person.name.trim().split(RegExp(r'\s+')).first;
    final relation = switch (state) {
      'friends' => 'Friends',
      'outgoing' => 'Request sent',
      'incoming' => first.isEmpty ? 'Wants to be friends' : '$first wants to be friends',
      _ => null,
    };
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        _Hero(
          person: person,
          bio: profile.bio,
          joinedAt: profile.joinedAt,
          extra: [
            if (relation != null) ...[const SizedBox(height: 8), _Chip(text: relation, check: state == 'friends')],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: _FriendButton(store: store, person: person, state: state)),
                const SizedBox(width: 8),
                _MoreButton(store: store, person: person, friends: state == 'friends', onCopy: () => _copyLink(context, person.id)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        _Stats(
          items: [
            (profile.friends, profile.friends == 1 ? 'friend' : 'friends', null),
            (profile.folders.length, profile.folders.length == 1 ? 'public folder' : 'public folders', null),
            (followers, followers == 1 ? 'follower' : 'followers', null),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Icon(Icons.public_rounded, size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text('Public folders', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 12),
        if (profile.folders.isEmpty)
          _Message(
            icon: Icons.folder_open_rounded,
            title: first.isEmpty ? 'Nothing public yet' : '$first has nothing public yet',
            text: state == 'friends' ? 'Folders they share with you show on your Home.' : 'When they make a folder public, it shows here.',
            compact: true,
          )
        else
          _Grid(
            children: [
              for (final f in profile.folders)
                _PublicFolderTile(
                  folder: f,
                  onTap: () => _push(context, SharedFolderScreen(store: store, ownerId: person.id, folderId: f.id)),
                  onFollow: f.shared ? null : () => _follow(context, profile, f),
                ),
            ],
          ),
      ],
    );
  }

  Future<void> _follow(BuildContext context, Profile profile, ProfileFolder f) async {
    final on = !f.following;
    final ok = await succeeded(context, () => store.social.follow(profile.person.id, f.id, on));
    if (!ok || !mounted) return;
    f.json['following'] = on;
    f.json['followers'] = f.followers + (on ? 1 : -1);
    setState(() {});
    if (context.mounted) toast(context, on ? 'Following ${f.name}. It shows on your Home.' : 'Unfollowed ${f.name}');
  }

  Future<void> _copyLink(BuildContext context, String id) async {
    await Clipboard.setData(ClipboardData(text: profileLinkFor(id)));
    if (context.mounted) toast(context, 'Profile link copied');
  }
}

/// Photo, name, @username, bio and join date, centered.
class _Hero extends StatelessWidget {
  const _Hero({required this.person, required this.bio, required this.joinedAt, this.avatarBadge, this.extra = const []});
  final Person person;
  final String bio;
  final DateTime? joinedAt;
  final Widget? avatarBadge;
  final List<Widget> extra;

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final joined = joinedAt;
    return Column(
      children: [
        const SizedBox(height: 8),
        Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: scheme.outlineVariant)),
              child: PersonAvatar(person: person, size: 100),
            ),
            if (avatarBadge != null) Positioned(right: -2, bottom: -2, child: avatarBadge!),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          personName(person),
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
        ),
        if (person.username != null && person.name.isNotEmpty)
          Text('@${person.username}', style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant)),
        if (bio.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(bio, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge?.copyWith(height: 1.4)),
        ],
        if (joined != null) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.calendar_today_outlined, size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                'Joined ${_months[joined.month - 1]} ${joined.year}',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ],
        ...extra,
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.check = false});
  final String text;
  final bool check;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (check) ...[Icon(Icons.check_rounded, size: 15, color: scheme.onSecondaryContainer), const SizedBox(width: 4)],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSecondaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// Counts in a bordered row; the ones with a tap open their list.
class _Stats extends StatelessWidget {
  const _Stats({required this.items});
  final List<(int, String, VoidCallback?)> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) VerticalDivider(width: 1, color: scheme.outlineVariant),
              Expanded(
                child: InkWell(
                  onTap: items[i].$3,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                    child: Column(
                      children: [
                        Text('${items[i].$1}', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                        Text(
                          items[i].$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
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

/// Two folder tiles per row on phones, more on wider screens.
class _Grid extends StatelessWidget {
  const _Grid({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GridView(
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    padding: EdgeInsets.zero,
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 220,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 0.92,
    ),
    children: children,
  );
}

/// Someone's public folder: its newest pictures, name, counts and Follow.
class _PublicFolderTile extends StatelessWidget {
  const _PublicFolderTile({required this.folder, required this.onTap, this.onFollow});
  final ProfileFolder folder;
  final VoidCallback onTap;
  final VoidCallback? onFollow;

  @override
  Widget build(BuildContext context) {
    final f = folder;
    final theme = Theme.of(context);
    final p = Palette.of(context);
    final covers = f.covers.take(3).toList();
    final tint = folderColor(f.color);
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusLg), side: BorderSide(color: p.border)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: covers.isEmpty
                  ? ColoredBox(
                      color: tint.withValues(alpha: 0.18),
                      child: Center(child: Text(f.emoji, style: const TextStyle(fontSize: 40))),
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 3, child: PostImage(url: covers[0], iconSize: 22)),
                        if (covers.length > 1) ...[
                          const SizedBox(width: 2),
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: PostImage(url: covers[1], iconSize: 18)),
                                if (covers.length > 2) ...[
                                  const SizedBox(height: 2),
                                  Expanded(child: PostImage(url: covers[2], iconSize: 18)),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          covers.isEmpty ? f.name : '${f.emoji} ${f.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(
                          [
                            '${f.count} ${f.count == 1 ? 'post' : 'posts'}',
                            if (f.followers > 0) '${f.followers} ${f.followers == 1 ? 'follower' : 'followers'}',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: p.text3),
                        ),
                      ],
                    ),
                  ),
                  if (onFollow != null)
                    IconButton.filledTonal(
                      tooltip: f.following ? 'Unfollow' : 'Follow',
                      visualDensity: VisualDensity.compact,
                      isSelected: f.following,
                      onPressed: onFollow,
                      icon: Icon(f.following ? Icons.check_rounded : Icons.add_rounded, size: 20),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Add friend / Requested / Accept / Message, depending on how you know them.
class _FriendButton extends StatefulWidget {
  const _FriendButton({required this.store, required this.person, required this.state});
  final Store store;
  final Person person;
  final String state;

  @override
  State<_FriendButton> createState() => _FriendButtonState();
}

class _FriendButtonState extends State<_FriendButton> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() fn, [String? done]) async {
    setState(() => _busy = true);
    final ok = await succeeded(context, fn);
    if (mounted) setState(() => _busy = false);
    if (ok && done != null && mounted) toast(context, done);
  }

  @override
  Widget build(BuildContext context) {
    final social = widget.store.social;
    final p = widget.person;
    final spinner = const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
    switch (widget.state) {
      case 'friends':
        return FilledButton.icon(
          onPressed: _busy
              ? null
              : () => _run(() async {
                  final c = await social.openDirect(p.id);
                  if (mounted) await openConversation(context, widget.store, c.id);
                }),
          icon: _busy ? spinner : const Icon(Icons.chat_bubble_outline_rounded, size: 18),
          label: const Text('Message'),
        );
      case 'incoming':
        return Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _busy ? null : () => _run(() => social.respond(p.id, true), 'You and ${personName(p)} are friends'),
                icon: _busy ? spinner : const Icon(Icons.check_rounded, size: 18),
                label: const Text('Accept'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(onPressed: _busy ? null : () => _run(() => social.respond(p.id, false)), child: const Text('Decline')),
          ],
        );
      case 'outgoing':
        return OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => social.unfriend(p.id), 'Request cancelled'),
          icon: _busy ? spinner : const Icon(Icons.schedule_rounded, size: 18),
          label: const Text('Requested · Cancel'),
        );
      default:
        return FilledButton.icon(
          onPressed: _busy ? null : () => _run(() => social.request(userId: p.id).then((_) {}), 'Friend request sent'),
          icon: _busy ? spinner : const Icon(Icons.person_add_alt_1_rounded, size: 18),
          label: const Text('Add friend'),
        );
    }
  }
}

/// ⋯ next to the friend button: copy link, remove friend, block.
class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.store, required this.person, required this.friends, required this.onCopy});
  final Store store;
  final Person person;
  final bool friends;
  final VoidCallback onCopy;

  Future<void> _open(BuildContext context) async {
    final scheme = Theme.of(context).colorScheme;
    final name = personName(person);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.link_rounded),
              title: const Text('Copy profile link'),
              onTap: () => Navigator.pop(sheet, 'copy'),
            ),
            if (friends)
              ListTile(
                leading: const Icon(Icons.person_remove_outlined),
                title: const Text('Remove friend'),
                onTap: () => Navigator.pop(sheet, 'unfriend'),
              ),
            ListTile(
              leading: Icon(Icons.block_rounded, color: scheme.error),
              title: Text('Block $name', style: TextStyle(color: scheme.error)),
              onTap: () => Navigator.pop(sheet, 'block'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case 'copy':
        onCopy();
      case 'unfriend':
        final unfriend = await confirm(
          context,
          icon: Icons.person_remove_outlined,
          title: 'Remove $name as a friend?',
          message: 'Folders you share with each other are unshared. You can ask to be friends again later.',
          confirmLabel: 'Remove',
          destructive: true,
        );
        if (unfriend && context.mounted && await succeeded(context, () => store.social.unfriend(person.id)) && context.mounted) {
          toast(context, '$name is no longer your friend');
        }
      case 'block':
        final block = await confirm(
          context,
          icon: Icons.block_rounded,
          title: 'Block $name?',
          message:
              'They will not be able to find you, message you or see your profile. You stop being friends, and '
              'folders you share with each other are unshared. You can unblock them in Friends.',
          confirmLabel: 'Block',
          destructive: true,
        );
        if (block && context.mounted && await succeeded(context, () => store.social.block(person.id)) && context.mounted) {
          toast(context, '$name is blocked');
          Navigator.of(context).maybePop();
        }
    }
  }

  @override
  Widget build(BuildContext context) => IconButton.outlined(
    tooltip: 'More',
    onPressed: () => _open(context),
    icon: const Icon(Icons.more_horiz_rounded),
  );
}

class _Links extends StatelessWidget {
  const _Links({required this.items});
  final List<(IconData, String, int, VoidCallback)> items;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Divider(height: 1, color: scheme.outlineVariant),
            ListTile(
              leading: Icon(items[i].$1, color: scheme.onSurfaceVariant),
              title: Text(items[i].$2),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (items[i].$3 > 0) Badge(label: Text('${items[i].$3}')),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
                ],
              ),
              onTap: items[i].$4,
            ),
          ],
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, required this.text, this.onRetry, this.compact = false});
  final IconData icon;
  final String title;
  final String text;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = Padding(
      padding: EdgeInsets.symmetric(horizontal: 24, vertical: compact ? 24 : 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(text, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          if (onRetry != null) ...[const SizedBox(height: 16), OutlinedButton(onPressed: onRetry, child: const Text('Try again'))],
        ],
      ),
    );
    return compact ? content : Center(child: SingleChildScrollView(child: content));
  }
}

/// Choose, take or remove your profile photo.
Future<void> changeProfilePhoto(BuildContext context, Store store) async {
  final auth = store.auth;
  final user = auth.user;
  if (user == null) return;
  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose a photo'),
            onTap: () => Navigator.pop(sheet, 'gallery'),
          ),
          if (!kIsWeb)
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(sheet, 'camera'),
            ),
          if (user.avatar != null)
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: Theme.of(sheet).colorScheme.error),
              title: Text('Remove photo', style: TextStyle(color: Theme.of(sheet).colorScheme.error)),
              onTap: () => Navigator.pop(sheet, 'remove'),
            ),
        ],
      ),
    ),
  );
  if (choice == null) return;
  try {
    if (choice == 'remove') {
      await auth.removePhoto();
      if (context.mounted) toast(context, 'Photo removed');
      return;
    }
    // Made small on the phone: a profile photo never needs more.
    final file = await ImagePicker().pickImage(
      source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 85,
      preferredCameraDevice: CameraDevice.front,
    );
    if (file == null) return;
    await auth.setPhoto(await file.readAsBytes());
    if (context.mounted) toast(context, 'Profile photo saved');
  } on AuthError catch (e) {
    if (context.mounted) toast(context, e.message);
  } catch (_) {
    if (context.mounted) toast(context, 'That photo could not be used. Try another one.');
  }
}

/// Name, @username and bio in one sheet.
Future<void> editProfile(BuildContext context, Store store) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _EditProfileSheet(store: store),
);

class _EditProfileSheet extends StatefulWidget {
  const _EditProfileSheet({required this.store});
  final Store store;

  @override
  State<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends State<_EditProfileSheet> {
  late final AuthUser _user = widget.store.auth.user!;
  late final _name = TextEditingController(text: _user.name);
  late final _username = TextEditingController(text: _user.username ?? '');
  late final _bio = TextEditingController(text: _user.bio);
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _username, _bio]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    _bio.dispose();
    super.dispose();
  }

  String get _cleanUsername => _username.text.trim().replaceFirst('@', '').toLowerCase();
  bool get _changed =>
      _name.text.trim() != _user.name || _bio.text.trim() != _user.bio || _cleanUsername != (_user.username ?? '');

  Future<void> _save() async {
    final usernameProblem = _cleanUsername != (_user.username ?? '') ? usernameError(_cleanUsername) : null;
    if (usernameProblem != null) {
      setState(() => _error = usernameProblem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final store = widget.store;
    try {
      if (_cleanUsername != (_user.username ?? '')) await store.social.setUsername(_cleanUsername);
      if (_name.text.trim() != _user.name) await store.auth.updateName(_name.text);
      if (_bio.text.trim() != _user.bio) await store.auth.updateBio(_bio.text);
      if (!mounted) return;
      toast(context, 'Profile saved');
      Navigator.pop(context);
    } catch (e) {
      final String message;
      if (e is SocialError) {
        message = e.message;
      } else if (e is AuthError) {
        message = e.message;
      } else {
        message = 'Something went wrong. Try again.';
      }
      if (mounted) setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Edit profile', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                maxLength: 80,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name', counterText: ''),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _username,
                maxLength: 30,
                autocorrect: false,
                textCapitalization: TextCapitalization.none,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  prefixText: '@',
                  helperText: 'Friends find you by it',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _bio,
                maxLength: 160,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Bio', hintText: 'A few words about you and what you save'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                style: fullWidthButton,
                onPressed: _busy || !_changed || _name.text.trim().isEmpty ? null : _save,
                child: _busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
