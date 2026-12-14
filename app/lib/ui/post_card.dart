import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/store.dart';
import '../models.dart';
import '../services/link_parser.dart';
import '../services/reminders.dart';
import 'dialogs.dart';
import 'folder_sheets.dart';
import 'gallery.dart';
import 'post_details.dart';
import 'theme.dart';
import 'undo.dart';
import 'widgets.dart';
import 'social/chats_screen.dart';
import 'social/common.dart' show postAttachment;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String formatDate(DateTime d) {
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return '$days days ago';
  return '${d.day} ${_months[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
}

/// Who or where a post is from: the handle, else the site.
String postTitle(Post post) {
  if (post.author != null) return '@${post.author}';
  final source = sourceLabel(post.platform, post.url);
  return post.platform == Platform2.other ? source : '$source post';
}

/// The line that says what a post is: the AI's description when there is one,
/// otherwise the original caption.
String? _summary(Post post) {
  final c = (post.aiDescription ?? post.caption)?.replaceAll(RegExp(r'\s+'), ' ').trim();
  return c == null || c.isEmpty ? null : c;
}

const _openChannel = MethodChannel('stash/open');

/// Android packages that play each platform's links, most common first.
const _apps = <Platform2, List<String>>{
  Platform2.tiktok: ['com.zhiliaoapp.musically', 'com.ss.android.ugc.trill', 'com.zhiliaoapp.musically.go'],
  Platform2.instagram: ['com.instagram.android', 'com.instagram.lite'],
  Platform2.youtube: ['com.google.android.youtube'],
  Platform2.facebook: ['com.facebook.katana', 'com.facebook.lite'],
  Platform2.x: ['com.twitter.android'],
  Platform2.pinterest: ['com.pinterest'],
};

/// Opens the original post in the platform's own app when it is installed,
/// and in the browser otherwise.
///
/// A plain "view this link" request is not enough on Android: the system
/// often answers it with the browser, which shows the post as a web page.
/// So the link is handed to the app by name first.
Future<void> openPost(BuildContext context, Store store, Post post) async {
  final uri = Uri.parse(post.url);
  // Opening it from here counts as having watched it.
  if (!post.watched) unawaited(store.mutate(() => store.repo.setWatched([post.id], true)));
  var ok = false;
  final apps = _apps[post.platform];
  if (!kIsWeb && Platform.isAndroid && apps != null) {
    try {
      ok = await _openChannel.invokeMethod<bool>('openInApp', {'url': post.url, 'packages': apps}) ?? false;
    } catch (_) {}
  }
  if (!ok && !kIsWeb && Platform.isIOS) {
    // Succeeds only when an installed app claims the link.
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalNonBrowserApplication);
    } catch (_) {}
  }
  if (!ok) {
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open this post')));
  }
}

enum PostAction { open, favorite, watched, remind, move, note, copy, send, delete }

Future<void> runPostAction(BuildContext context, Store store, Post post, PostAction action) async {
  switch (action) {
    case PostAction.open:
      await openPost(context, store, post);
    case PostAction.send:
      await sendToChat(context, store, postAttachment(post));
    case PostAction.move:
      final target = await pickFolder(context, store, currentId: post.folderId);
      if (target == null) return;
      if (context.mounted) await moveWithUndo(context, store, [post], target);
    case PostAction.note:
      final note = await _editNote(context, post);
      if (note != null) await store.mutate(() => store.repo.setNote(post.id, note));
    case PostAction.favorite:
      await store.mutate(() => store.repo.setFavorite(post.id, !post.favorite));
    case PostAction.watched:
      await store.mutate(() => store.repo.setWatched([post.id], !post.watched));
    case PostAction.remind:
      if (kIsWeb) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Reminders are available in the phone app')));
        return;
      }
      final when = await pickReminder(context, current: post.remindAt);
      if (when == null) return;
      if (when == clearReminder) {
        await Reminders.cancel(post.id);
        await store.mutate(() => store.repo.setReminder(post.id, null));
        return;
      }
      if (!context.mounted || !await Reminders.ensurePermission(context)) return;
      final ok = await Reminders.schedule(
        post.id,
        when,
        title: 'Saved for later: ${postTitle(post)}',
        body: post.aiDescription ?? post.caption,
      );
      if (ok) await store.mutate(() => store.repo.setReminder(post.id, when));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? 'Reminder set for ${reminderLabel(when)}'
                  : 'Could not set the reminder: ${Reminders.lastError ?? 'unknown error'}',
            ),
          ),
        );
      }
    case PostAction.copy:
      await Clipboard.setData(ClipboardData(text: post.url));
    case PostAction.delete:
      // Deleted at once; the snackbar offers Undo instead of a confirmation.
      await deleteWithUndo(context, store, [post.id]);
  }
}

Future<String?> _editNote(BuildContext context, Post post) => promptText(
  context,
  title: post.note == null ? 'Add a note' : 'Edit note',
  message: 'Only you see this. Clear it to remove the note.',
  hint: 'Why did you save this?',
  initial: post.note ?? '',
  maxLines: 5,
  allowEmpty: true,
);

/// The "more" affordance on a card: a short menu of what you can do with the post.
class _PostMenu extends StatelessWidget {
  const _PostMenu({required this.store, required this.post, required this.child});
  final Store store;
  final Post post;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Post actions',
    child: InkResponse(radius: 26, onTap: () => showPostMenu(context, store, post), child: child),
  );
}

/// The ··· menu, as a sheet: the same actions as on the website, plus the details.
Future<void> showPostMenu(BuildContext context, Store store, Post post) async {
  final reminder = post.remindAt != null && post.remindAt!.isAfter(DateTime.now());
  final action = await showModalBottomSheet<Object>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final scheme = Theme.of(sheet).colorScheme;
      Widget item(IconData icon, String label, Object value, {Color? color}) => ListTile(
        leading: Icon(icon, color: color ?? scheme.onSurfaceVariant),
        title: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w500)),
        onTap: () => Navigator.pop(sheet, value),
      );
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.85),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Row(
                    children: [
                      PostThumb(url: post.thumbnailUrl, platform: post.platform, size: 44, radius: 10),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          postTitle(post),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                item(
                  Icons.open_in_new_rounded,
                  post.platform == Platform2.other ? 'Open link' : 'Open in ${post.platform.label}',
                  PostAction.open,
                ),
                item(Icons.info_outline_rounded, 'Details', 'details'),
                item(
                  post.favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  post.favorite ? 'Remove from favorites' : 'Add to favorites',
                  PostAction.favorite,
                ),
                item(
                  post.watched ? Icons.remove_done_rounded : Icons.check_circle_outline_rounded,
                  post.watched ? 'Mark as not watched' : 'Mark as watched',
                  PostAction.watched,
                ),
                item(Icons.notifications_none_rounded, reminder ? 'Change reminder' : 'Remind me', PostAction.remind),
                item(Icons.drive_file_move_outline, 'Move to…', PostAction.move),
                item(Icons.sticky_note_2_outlined, post.note == null ? 'Add a note' : 'Edit note', PostAction.note),
                if (store.auth.hasAccount) item(Icons.send_outlined, 'Send to a friend', PostAction.send),
                item(Icons.link_rounded, 'Copy link', PostAction.copy),
                const Divider(height: 1),
                item(Icons.delete_outline_rounded, 'Delete', PostAction.delete, color: scheme.error),
              ],
            ),
          ),
        ),
      );
    },
  );
  if (!context.mounted) return;
  if (action == 'details') {
    await showPostDetails(context, store, post);
  } else if (action is PostAction) {
    await runPostAction(context, store, post, action);
  }
}

/// Visual card for folder grids: tall thumbnail with the author over it, the
/// description (tap "Show more" for the full text) and date underneath.
///
/// When [onSelect] is given, a long press starts selecting instead of opening
/// the details; while [selected] is non-null the grid is in selection mode
/// and a tap toggles this tile.
class PostTile extends StatelessWidget {
  const PostTile({super.key, required this.store, required this.post, this.selected, this.onSelect});
  final Store store;
  final Post post;
  final bool? selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    final p = Palette.of(context);
    final caption = _summary(post);
    final selecting = selected != null;

    return Semantics(
      button: true,
      selected: selected,
      label: '${postTitle(post)}. ${caption ?? ''}',
      // The website's post card: a bordered card, the picture on top, the
      // text and the ··· menu inside.
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(color: selected == true ? scheme.primary : p.border, width: selected == true ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: selecting ? onSelect : () => openPost(context, store, post),
          onLongPress: onSelect ?? () => showPostDetails(context, store, post),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              AspectRatio(
                aspectRatio: 16 / 10,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PostImage(url: post.thumbnailUrl, platform: post.platform, iconSize: 30),
                    Positioned(left: 8, top: 8, child: PlatformBadge(post.platform, size: 22)),
                    if (post.media.length > 1) Positioned(right: 8, bottom: 8, child: PhotoCount(post.media.length)),
                    if (selecting) ...[
                      if (selected!) Positioned.fill(child: ColoredBox(color: scheme.primary.withValues(alpha: 0.28))),
                      Positioned(
                        right: 8,
                        top: 8,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: selected! ? scheme.primary : const Color(0x59000000),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: selected! ? Icon(Icons.check_rounded, size: 16, color: scheme.onPrimary) : null,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 2, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        postTitle(post),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(fontSize: 13.5),
                      ),
                    ),
                    if (!selecting)
                      _PostMenu(
                        store: store,
                        post: post,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(Icons.more_horiz_rounded, color: p.text3, size: 20),
                        ),
                      )
                    else
                      const SizedBox(height: 32),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                child: ExpandableText(
                  caption ?? (post.metaStatus == 0 ? 'Preview loads when you are online' : 'No description yet'),
                  ai: post.aiDescription != null,
                  style: theme.textTheme.bodySmall?.copyWith(
                    height: 1.35,
                    fontSize: 13,
                    color: caption == null ? muted : scheme.onSurface,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                child: Row(
                  children: [
                    Text(formatDate(post.createdAt), style: theme.textTheme.labelSmall?.copyWith(color: p.text3)),
                    if (post.watched) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.check_circle_rounded, size: 13, color: muted, semanticLabel: 'Watched'),
                    ],
                    if (post.note != null) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.sticky_note_2_outlined, size: 13, color: muted),
                    ],
                    if (post.remindAt != null && post.remindAt!.isAfter(DateTime.now())) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.notifications_active_outlined,
                        size: 13,
                        color: scheme.primary,
                        semanticLabel: 'Reminder set',
                      ),
                    ],
                    if (post.favorite) ...[
                      const SizedBox(width: 6),
                      const Icon(Icons.favorite_rounded, size: 13, color: Color(0xFFE5484D), semanticLabel: 'Favorite'),
                    ],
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

/// Compact row, used for search results.
class PostCard extends StatelessWidget {
  const PostCard({super.key, required this.store, required this.post, this.showFolder = false});
  final Store store;
  final Post post;

  /// Search results show which folder each post lives in.
  final bool showFolder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final folder = showFolder ? store.folderById(post.folderId) : null;
    final caption = _summary(post);

    return InkWell(
      onTap: () => openPost(context, store, post),
      onLongPress: () => showPostDetails(context, store, post),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 8, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PostThumb(url: post.thumbnailUrl, platform: post.platform, size: 72, radius: 12),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    postTitle(post),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  ExpandableText(
                    caption ?? (post.metaStatus == 0 ? 'Preview loads when you are online' : post.url),
                    ai: post.aiDescription != null,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.3),
                  ),
                  if (post.note != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '“${post.note}”',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted, fontStyle: FontStyle.italic),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    [formatDate(post.createdAt), if (folder != null) '${folder.emoji} ${folder.name}'].join('  ·  '),
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                ],
              ),
            ),
            _PostMenu(
              store: store,
              post: post,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(Icons.more_vert_rounded, color: muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "All" plus one chip per platform in [options]. Hidden when there is
/// nothing to choose between.
class PlatformFilter extends StatelessWidget {
  const PlatformFilter({super.key, required this.value, required this.options, required this.onChanged});
  final Platform2? value;
  final List<Platform2> options;
  final ValueChanged<Platform2?> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (options.length < 2) return const SizedBox(height: 8);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        children: [
          for (final (p, label) in <(Platform2?, String)>[(null, 'All'), for (final o in options) (o, o.label)])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Semantics(
                button: true,
                selected: value == p,
                child: Material(
                  color: value == p ? scheme.primaryContainer : scheme.surfaceContainerLow,
                  shape: StadiumBorder(
                    side: BorderSide(color: value == p ? scheme.primary.withValues(alpha: 0.5) : scheme.outlineVariant),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onChanged(p),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: value == p ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
