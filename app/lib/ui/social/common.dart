import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/store.dart';
import '../../models.dart';
import '../../services/link_parser.dart';
import '../../services/social.dart';
import '../dialogs.dart';
import '../folder_sheets.dart';
import '../theme.dart';
import 'profile_screen.dart';

/// Their profile photo, or a round initial on a color picked from the
/// person's id, so everyone keeps their color across screens. Given a
/// [store], tapping it opens their profile.
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({super.key, required this.person, this.size = 40, this.store});
  final Person? person;
  final double size;
  final Store? store;

  @override
  Widget build(BuildContext context) {
    final photo = person?.avatar;
    final face = photo == null
        ? _initial(context)
        : ClipOval(
            child: CachedNetworkImage(
              imageUrl: photo,
              width: size,
              height: size,
              fit: BoxFit.cover,
              placeholder: (context, _) => _initial(context),
              errorWidget: (context, _, _) => _initial(context),
            ),
          );
    final p = person;
    final s = store;
    if (p == null || s == null) return face;
    return Semantics(
      button: true,
      label: '${p.displayName}\'s profile',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => showProfile(context, s, p.id),
        child: ExcludeSemantics(child: face),
      ),
    );
  }

  Widget _initial(BuildContext context) {
    final id = person?.id ?? '';
    final hue = id.codeUnits.fold<int>(0, (h, c) => (h * 31 + c) % 360).toDouble();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = HSLColor.fromAHSL(1, hue, 0.55, dark ? 0.32 : 0.82).toColor();
    final fg = HSLColor.fromAHSL(1, hue, 0.6, dark ? 0.86 : 0.28).toColor();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: person == null ? Colors.grey : bg, shape: BoxShape.circle),
      child: Text(
        person?.initial ?? '?',
        style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: size * 0.42),
      ),
    );
  }
}

/// Your own photo, or the first letter of your name.
class MyAvatar extends StatelessWidget {
  const MyAvatar({super.key, required this.store, this.size = 40});
  final Store store;
  final double size;

  @override
  Widget build(BuildContext context) {
    final u = store.auth.user;
    if (u == null) return PersonAvatar(person: null, size: size);
    return PersonAvatar(
      person: Person(id: u.id, name: u.name.isNotEmpty ? u.name : u.email, username: u.username, avatar: Person.photoUrl(u.avatar)),
      size: size,
    );
  }
}

/// Someone's profile, as a full page.
Future<void> showProfile(BuildContext context, Store store, String userId) => Navigator.of(context).push(
  MaterialPageRoute<void>(builder: (_) => ProfileScreen(store: store, userId: userId == store.social.me ? null : userId)),
);

/// Two or three overlapping avatars for a group.
class AvatarStack extends StatelessWidget {
  const AvatarStack({super.key, required this.people, this.size = 44});
  final List<Person> people;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (people.isEmpty) return PersonAvatar(person: null, size: size);
    if (people.length == 1) return PersonAvatar(person: people.first, size: size);
    final small = size * 0.68;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: PersonAvatar(person: people[0], size: small),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2),
              ),
              child: PersonAvatar(person: people[1], size: small),
            ),
          ),
        ],
      ),
    );
  }
}

String personSubtitle(Person p) => p.username != null ? '@${p.username}' : '';

void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Runs a server call and shows its error, if any. Returns null on failure.
Future<T?> guarded<T>(BuildContext context, Future<T> Function() run) async {
  try {
    return await run();
  } catch (e) {
    if (context.mounted) toast(context, e is SocialError ? e.message : 'Something went wrong. Try again.');
    return null;
  }
}

/// Like [guarded] for calls with no result: true when it worked.
Future<bool> succeeded(BuildContext context, Future<void> Function() run) async {
  try {
    await run();
    return true;
  } catch (e) {
    if (context.mounted) toast(context, e is SocialError ? e.message : 'Something went wrong. Try again.');
    return false;
  }
}

/// Pick friends (several, or one with [single]).
Future<List<Person>?> pickFriends(
  BuildContext context,
  Store store, {
  required String title,
  String confirm = 'Done',
  Set<String> exclude = const {},
  bool single = false,
}) => showModalBottomSheet<List<Person>>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _FriendPicker(store: store, title: title, confirm: confirm, exclude: exclude, single: single),
);

class _FriendPicker extends StatefulWidget {
  const _FriendPicker({
    required this.store,
    required this.title,
    required this.confirm,
    required this.exclude,
    required this.single,
  });
  final Store store;
  final String title;
  final String confirm;
  final Set<String> exclude;
  final bool single;

  @override
  State<_FriendPicker> createState() => _FriendPickerState();
}

class _FriendPickerState extends State<_FriendPicker> {
  final _picked = <String>{};
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.store.social.friends.where((f) => !widget.exclude.contains(f.id)).toList();
    final q = _q.toLowerCase();
    final shown = all
        .where((f) => q.isEmpty || f.name.toLowerCase().contains(q) || (f.username ?? '').contains(q))
        .toList();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(title: widget.title),
            if (all.length > 6)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search friends'),
                  onChanged: (v) => setState(() => _q = v.trim()),
                ),
              ),
            if (all.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Text('No friends to pick yet. Add friends on the Friends screen first.'),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final f in shown)
                    widget.single
                        ? ListTile(
                            leading: PersonAvatar(person: f),
                            title: Text(f.displayName),
                            subtitle: f.username == null ? null : Text('@${f.username}'),
                            onTap: () => Navigator.pop(context, [f]),
                          )
                        : CheckboxListTile(
                            secondary: PersonAvatar(person: f),
                            title: Text(f.displayName),
                            subtitle: f.username == null ? null : Text('@${f.username}'),
                            value: _picked.contains(f.id),
                            onChanged: (v) => setState(() => v == true ? _picked.add(f.id) : _picked.remove(f.id)),
                          ),
                ],
              ),
            ),
            if (!widget.single && all.isNotEmpty)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: FilledButton(style: fullWidthButton, 
                    onPressed: _picked.isEmpty
                        ? null
                        : () => Navigator.pop(context, [
                            for (final f in all)
                              if (_picked.contains(f.id)) f,
                          ]),
                    child: Text(_picked.isEmpty ? widget.confirm : '${widget.confirm} (${_picked.length})'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A post as a chat attachment.
Map<String, Object?> postAttachment(Post p) {
  final title = (p.caption ?? p.aiDescription ?? '').trim();
  return {
    'type': 'post',
    'url': p.url,
    'title': title.isEmpty ? null : (title.length > 300 ? title.substring(0, 300) : title),
    'thumbnail': p.thumbnailUrl,
    'platform': p.platform.name,
    'author': p.authorName ?? p.author,
    'description': p.aiDescription,
  };
}

Future<void> openUrl(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    if (context.mounted) toast(context, 'Could not open the link');
  }
}

/// Saves a friend's post into one of your folders (picked here). Says so.
Future<void> saveCopyFlow(
  BuildContext context,
  Store store, {
  required String url,
  String? platform,
  String? author,
  String? authorName,
  String? caption,
  String? thumbnail,
}) async {
  final link = canonicalize(url) ?? LinkInfo(platform: Platform2.parse(platform), url: url);
  final existing = await store.repo.findByUrl([url, link.url]);
  if (!context.mounted) return;
  if (existing != null) {
    toast(context, 'You already saved this, in ${store.folderById(existing.folderId)?.name ?? 'your library'}');
    return;
  }
  final folder = await pickFolder(context, store);
  if (folder == null) return;
  await store.mutate(() async {
    await store.repo.insertPost(
      link: link.platform == Platform2.other && platform != null
          ? LinkInfo(platform: Platform2.parse(platform), url: link.url, author: link.author)
          : link,
      sourceUrl: url,
      folderId: folder.id,
      meta: PostMeta(
        url: link.url,
        resolved: true,
        author: author ?? link.author,
        authorName: authorName,
        caption: caption,
        thumbnailUrl: thumbnail,
        ok: true,
      ),
    );
  });
  if (context.mounted) toast(context, 'Saved to ${folder.name}');
}

/// Typing an @username, invite link or email: what kind of search it is.
String? usernameError(String v) {
  final s = v.trim().replaceFirst('@', '').toLowerCase();
  if (s.length < 3 || s.length > 20) return 'Use 3 to 20 characters';
  if (!RegExp(r'^[a-z0-9_.]+$').hasMatch(s)) return 'Use letters, numbers, dots and underscores';
  return null;
}


/// A chat's picture: the group photo when it has one, otherwise the faces of
/// the other people in it.
class ChatAvatar extends StatelessWidget {
  const ChatAvatar({super.key, required this.conversation, required this.me, this.size = 40});
  final Conversation conversation;
  final String me;
  final double size;

  @override
  Widget build(BuildContext context) {
    final photo = conversation.isGroup ? conversation.photo : null;
    final faces = AvatarStack(people: conversation.others(me), size: size);
    if (photo == null) return faces;
    return ClipOval(
      child: CachedNetworkImage(
        imageUrl: photo,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorWidget: (_, _, _) => faces,
      ),
    );
  }
}
