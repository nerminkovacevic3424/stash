import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';

import '../../data/store.dart';
import '../../models.dart';
import '../../services/social.dart';
import '../dialogs.dart';
import '../gallery.dart';
import '../theme.dart';
import '../widgets.dart';
import 'chat_media.dart';
import 'common.dart';
import 'friends_screen.dart';
import 'shared_screens.dart';

String _time(DateTime t) {
  final now = DateTime.now();
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return hm;
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${t.day} ${m[t.month - 1]}';
}

String _day(DateTime t) {
  final now = DateTime.now();
  final d = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  if (d == today) return 'Today';
  if (d == today.subtract(const Duration(days: 1))) return 'Yesterday';
  const m = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return '${t.day} ${m[t.month - 1]}${t.year == now.year ? '' : ' ${t.year}'}';
}

String preview(Message? m, String me) {
  if (m == null) return 'No messages yet';
  if (m.deleted) return 'Message deleted';
  final who = m.kind == 'system' ? '' : (m.sender?.id == me ? 'You: ' : '');
  if (m.kind == 'post') return '${who}sent a post';
  if (m.kind == 'folder') return '${who}sent a folder';
  if (m.kind == 'media') return '$who${mediaSummary(m.attachment?.media ?? const [], m.text)}';
  if (m.kind == 'call') return '${m.attachment?.json['video'] == true ? '📹' : '📞'} ${callLabel(m, me)}';
  return '$who${m.text}';
}


/// "Video call · 1:05", "Missed voice call", "You declined a video call"…
String callLabel(Message m, String me) {
  final a = m.attachment?.json ?? const {};
  final kind = '${a['group'] == true ? 'group ' : ''}${a['video'] == true ? 'video call' : 'voice call'}';
  final mine = m.sender?.id == me;
  return switch (a['status']) {
    'missed' when a['group'] == true => mine ? '${kind[0].toUpperCase()}${kind.substring(1)} · nobody joined' : 'Missed $kind',
    'missed' => mine ? 'Unanswered $kind' : 'Missed $kind',
    'declined' => mine ? '${kind[0].toUpperCase()}${kind.substring(1)} declined' : 'You declined a $kind',
    _ => m.text,
  };
}

Future<void> openConversation(BuildContext context, Store store, String id) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ConversationScreen(store: store, conversationId: id),
  ),
);

/// New chat: one friend, or several for a group.
Future<void> newChatFlow(BuildContext context, Store store) async {
  final kind = await chooseOption<String>(
    context,
    title: 'New chat',
    options: const [
      Option('direct', Icons.person_outline_rounded, 'Message a friend', 'A chat with one person'),
      Option('group', Icons.groups_outlined, 'New group', 'Name it and add friends'),
    ],
  );
  if (kind == null || !context.mounted) return;
  if (kind == 'direct') {
    final picked = await pickFriends(context, store, title: 'Message a friend', single: true);
    if (picked == null || picked.isEmpty || !context.mounted) return;
    final c = await guarded(context, () => store.social.openDirect(picked.first.id));
    if (c != null && context.mounted) await openConversation(context, store, c.id);
    return;
  }
  final title = await promptText(context, title: 'Name the group', hint: 'e.g. Dinner club', confirmLabel: 'Next');
  if (title == null || !context.mounted) return;
  final members = await pickFriends(context, store, title: 'Add friends to "$title"', confirm: 'Create group');
  if (members == null || members.isEmpty || !context.mounted) return;
  final c = await guarded(context, () => store.social.createGroup(title.trim(), [for (final m in members) m.id]));
  if (c != null && context.mounted) await openConversation(context, store, c.id);
}

/// Pick a chat, then send [attachment] there.
Future<void> sendToChat(BuildContext context, Store store, Map<String, Object?> attachment) async {
  if (!store.auth.hasAccount) {
    toast(context, 'Sign in to send things to friends');
    return;
  }
  unawaited(store.social.refresh());
  final target = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => ListenableBuilder(
      listenable: store.social,
      builder: (sheet, _) {
        final social = store.social;
        final chats = social.conversations.where((c) => c.canSend).toList();
        final withChat = {
          for (final c in chats)
            if (!c.isGroup) ...c.others(social.me).map((p) => p.id),
        };
        final friends = social.friends.where((f) => !withChat.contains(f.id)).toList();
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.75),
          child: ListView(
            shrinkWrap: true,
            children: [
              const SheetHeader(title: 'Send to'),
              if (chats.isEmpty && friends.isEmpty)
                const Padding(padding: EdgeInsets.all(20), child: Text('Add friends first, on the Friends screen.')),
              for (final c in chats)
                ListTile(
                  leading: ChatAvatar(conversation: c, me: social.me, size: 40),
                  title: Text(c.titleFor(social.me), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: c.isGroup ? Text('${c.members.length} people') : null,
                  onTap: () => Navigator.pop(sheet, c.id),
                ),
              for (final f in friends)
                ListTile(
                  leading: PersonAvatar(person: f),
                  title: Text(f.displayName),
                  subtitle: f.username == null ? null : Text('@${f.username}'),
                  onTap: () => Navigator.pop(sheet, 'user:${f.id}'),
                ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    ),
  );
  if (target == null || !context.mounted) return;
  var id = target;
  if (target.startsWith('user:')) {
    final c = await guarded(context, () => store.social.openDirect(target.substring(5)));
    if (c == null) return;
    id = c.id;
  }
  if (!context.mounted) return;
  final sent = await guarded(context, () => store.social.send(id, attachment: attachment, clientId: newClientId()));
  if (sent != null && context.mounted) {
    final c = store.social.conversations.where((x) => x.id == id).firstOrNull;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Sent to ${c?.titleFor(store.social.me) ?? 'chat'}'),
        action: SnackBarAction(label: 'Open', onPressed: () => openConversation(context, store, id)),
      ),
    );
  }
}

class ChatsScreen extends StatefulWidget {
  const ChatsScreen({super.key, required this.store});
  final Store store;

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> {
  Store get store => widget.store;

  @override
  void initState() {
    super.initState();
    if (store.auth.hasAccount) unawaited(store.social.refreshConversations().catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chats'),
        actions: [
          if (store.auth.hasAccount)
            ListenableBuilder(
              listenable: store.social,
              builder: (context, _) => IconButton(
                tooltip: 'Friends',
                icon: Badge(
                  isLabelVisible: store.social.requests > 0,
                  label: Text('${store.social.requests}'),
                  child: const Icon(Icons.people_outline_rounded),
                ),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FriendsScreen(store: store))),
              ),
            ),
        ],
      ),
      floatingActionButton: store.auth.hasAccount
          ? FloatingActionButton.extended(
              onPressed: () => newChatFlow(context, store),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('New chat'),
            )
          : null,
      body: !store.auth.hasAccount
          ? const NeedsAccount(what: 'chats')
          : ListenableBuilder(
              listenable: store.social,
              builder: (context, _) {
                final social = store.social;
                if (social.conversations.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        social.loaded ? 'No chats yet. Start one with a friend, or send them a post.' : 'Loading…',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  );
                }
                return RefreshIndicator(
                  onRefresh: () => social.refreshConversations(),
                  child: ListView.builder(
                    padding: const EdgeInsets.only(bottom: 96),
                    itemCount: social.conversations.length,
                    itemBuilder: (context, i) {
                      final c = social.conversations[i];
                      final bold = c.unread > 0;
                      return ListTile(
                        leading: ChatAvatar(conversation: c, me: social.me, size: 48),
                        title: Text(
                          c.titleFor(social.me),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600),
                        ),
                        subtitle: social.typingIn(c.id).isNotEmpty
                            ? Text(
                                c.isGroup ? '${personName(social.typingIn(c.id).first)} is writing…' : 'writing…',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: scheme.primary, fontStyle: FontStyle.italic),
                              )
                            : Row(
                                children: [
                                  if (c.lastMessage case final last?)
                                    if (last.sender?.id == social.me && !last.deleted && last.kind != 'system')
                                      Padding(
                                        padding: const EdgeInsets.only(right: 4),
                                        child: Ticks(receipt: c.receiptOf(last)),
                                      ),
                                  Expanded(
                                    child: Text(
                                      preview(c.lastMessage, social.me),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: bold ? scheme.onSurface : scheme.onSurfaceVariant),
                                    ),
                                  ),
                                ],
                              ),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _time(c.lastMessage?.createdAt ?? c.updatedAt),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (bold) ...[const SizedBox(height: 4), Badge(label: Text('${c.unread}'))],
                          ],
                        ),
                        onTap: () => openConversation(context, store, c.id),
                      );
                    },
                  ),
                );
              },
            ),
    );
  }
}

class ConversationScreen extends StatefulWidget {
  const ConversationScreen({super.key, required this.store, required this.conversationId});
  final Store store;
  final String conversationId;

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> {
  Store get store => widget.store;
  Social get social => store.social;
  String get id => widget.conversationId;

  final _text = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription<SocialEvent>? _events;

  /// Picked photos and videos, waiting for Send.
  List<StagedMedia> _staged = [];

  /// The files of media messages still sending or failed, by client id, for retries.
  final Map<String, List<StagedMedia>> _outbox = {};
  bool _picking = false;

  /// The message the next one answers.
  Message? _replying;
  final _input = FocusNode();

  /// Messages on screen, to scroll to the one a reply answers.
  final Map<int, GlobalKey> _tileKeys = {};
  int? _flash;

  /// Oldest first.
  List<Message> _messages = [];
  bool _loading = true;
  bool _more = false;
  bool _loadingOlder = false;
  String? _error;

  Conversation? get _conversation => social.conversations.where((c) => c.id == id).firstOrNull;

  @override
  void initState() {
    super.initState();
    _events = social.events.listen(_onEvent);
    _scroll.addListener(() {
      // The list is reversed: the far end is the top.
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 300) unawaited(_older());
    });
    unawaited(_load());
    _text.addListener(() {
      setState(() {});
      _findMention();
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    _input.dispose();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final (list, more) = await social.messages(id);
      if (!mounted) return;
      setState(() {
        _messages = _merge(_messages, list);
        _more = more;
        _loading = false;
        _error = null;
      });
      _markRead();
      if (_conversation == null) unawaited(social.refreshConversations().catchError((_) {}));
    } catch (e) {
      if (mounted)
        setState(() {
          _loading = false;
          _error = e.toString();
        });
    }
  }

  Future<void> _older() async {
    if (!_more || _loadingOlder || _messages.isEmpty) return;
    _loadingOlder = true;
    try {
      final first = _messages.firstWhere((m) => m.pending == null, orElse: () => _messages.first);
      final (list, more) = await social.messages(id, before: first.id);
      if (mounted)
        setState(() {
          _messages = _merge(_messages, list);
          _more = more;
        });
    } catch (_) {
    } finally {
      _loadingOlder = false;
    }
  }

  /// Catches up after the live connection was down.
  Future<void> _catchUp() async {
    final last = _messages.lastWhere(
      (m) => m.pending == null,
      orElse: () => _messages.isEmpty
          ? Message.fromJson(const {'id': 0, 'conversationId': '', 'kind': 'text', 'createdAt': '1970-01-01T00:00:00Z'})
          : _messages.last,
    );
    if (last.id == 0) return _load();
    try {
      final (list, _) = await social.messages(id, after: last.id);
      if (mounted && list.isNotEmpty) {
        setState(() => _messages = _merge(_messages, list));
        _markRead();
      }
    } catch (_) {}
  }

  List<Message> _merge(List<Message> current, List<Message> incoming) {
    final out = [...current];
    for (final m in incoming) {
      final i = out.indexWhere(
        (x) =>
            (m.clientId != null && x.clientId == m.clientId) ||
            (x.pending == null && m.pending == null && x.id == m.id),
      );
      if (i >= 0) {
        out[i] = m;
      } else {
        out.add(m);
      }
    }
    out.sort((a, b) {
      // Pending messages stay at the bottom until the server numbers them.
      if ((a.pending == null) != (b.pending == null)) return a.pending == null ? -1 : 1;
      return a.pending == null ? a.id.compareTo(b.id) : a.createdAt.compareTo(b.createdAt);
    });
    return out;
  }

  void _onEvent(SocialEvent e) {
    if (e.type == 'hello') {
      unawaited(_catchUp());
    } else if (e.type == 'message') {
      final m = Message.fromJson(e.data['message'] as Map<String, dynamic>);
      if (m.conversationId != id) return;
      setState(() => _messages = _merge(_messages, [m]));
      _markRead();
    } else if (e.type == 'conversation' && e.data['conversationId'] == id) {
      if (e.data['removed'] == true && mounted) {
        toast(context, 'You are no longer in this chat');
        Navigator.of(context).maybePop();
      }
    }
  }

  void _markRead() {
    final last = _messages.lastWhere(
      (m) => m.pending == null && m.id > 0,
      orElse: () =>
          Message.fromJson(const {'id': 0, 'conversationId': '', 'kind': 'text', 'createdAt': '1970-01-01T00:00:00Z'}),
    );
    if (last.id > 0) unawaited(social.markRead(id, last.id));
  }

  Future<void> _send({
    String? text,
    Map<String, Object?>? attachment,
    Message? retry,
    ReplyTo? reply,
    List<String> mentions = const [],
  }) async {
    final clientId = retry?.clientId ?? newClientId();
    final me = Person(id: social.me, name: store.auth.user?.name ?? '', username: store.auth.user?.username);
    final local = Message(
      id: retry?.id ?? -DateTime.now().microsecondsSinceEpoch,
      conversationId: id,
      sender: me,
      kind: retry?.kind ?? (attachment == null ? 'text' : attachment['type'] as String),
      text: retry?.text ?? text ?? '',
      attachment: retry?.attachment ?? (attachment == null ? null : Attachment(Map<String, dynamic>.from(attachment))),
      clientId: clientId,
      createdAt: retry?.createdAt ?? DateTime.now(),
      deleted: false,
      pending: 'sending',
      replyTo: retry?.replyTo ?? reply,
      mentions: retry?.mentions ?? mentions,
    );
    setState(() => _messages = _merge(_messages, [local]));
    try {
      final sent = await social.send(
        id,
        text: local.text.isEmpty ? null : local.text,
        attachment: local.attachment?.json,
        clientId: clientId,
        replyTo: local.replyTo?.id,
        mentions: local.mentions,
      );
      if (mounted) setState(() => _messages = _merge(_messages, [sent]));
    } catch (e) {
      if (!mounted) return;
      setState(() => _messages = _merge(_messages, [local.copyWith(pending: 'failed')]));
      toast(context, e.toString());
    }
  }

  void _sendText() {
    final t = _text.text.trim();
    final reply = _replying == null ? null : ReplyTo.of(_replying!);
    if (_staged.isNotEmpty) {
      final items = _staged;
      _text.clear();
      setState(() {
        _staged = [];
        _replying = null;
      });
      unawaited(_sendMedia(items, t, reply: reply));
      return;
    }
    if (t.isEmpty) return;
    // Only people whose "@Name" is still in the text.
    final mentions = {
      for (final p in _tagged)
        if (t.contains('@${p.displayName}')) p.id,
    }.toList();
    _text.clear();
    setState(() {
      _replying = null;
      _tagged = [];
      _mention = null;
    });
    unawaited(_send(text: t, reply: reply, mentions: mentions));
  }

  // ---- @mentions (groups only) ----

  /// People picked from the @ list for the message being written.
  List<Person> _tagged = [];

  /// The "@…" being typed right before the cursor: where it starts and what follows the @.
  ({int start, String q})? _mention;

  void _findMention() {
    final c = _conversation;
    final v = _text.value;
    ({int start, String q})? found;
    if (c != null && c.isGroup && v.selection.isValid && v.selection.isCollapsed) {
      final before = v.text.substring(0, v.selection.baseOffset.clamp(0, v.text.length));
      final m = RegExp(r'(^|\s)@([^\s@]{0,30})$').firstMatch(before);
      if (m != null) found = (start: before.length - m[2]!.length - 1, q: m[2]!);
    }
    if (found != _mention) setState(() => _mention = found);
  }

  List<Person> _suggestions() {
    final c = _conversation;
    final m = _mention;
    if (c == null || m == null) return const [];
    final q = m.q.toLowerCase();
    return c
        .others(social.me)
        .where((p) {
          final name = p.displayName.toLowerCase();
          return q.isEmpty ||
              name.startsWith(q) ||
              name.split(RegExp(r'\s+')).any((w) => w.startsWith(q)) ||
              (p.username?.toLowerCase().startsWith(q) ?? false);
        })
        .take(5)
        .toList();
  }

  void _pickMention(Person p) {
    final m = _mention;
    if (m == null) return;
    // Replace exactly the "@…" that was typed.
    final end = m.start + 1 + m.q.length;
    final text = _text.text;
    if (end > text.length || text.substring(m.start, end) != '@${m.q}') return setState(() => _mention = null);
    final insert = '@${p.displayName} ';
    _text.value = TextEditingValue(
      text: text.replaceRange(m.start, end, insert),
      selection: TextSelection.collapsed(offset: m.start + insert.length),
    );
    setState(() {
      if (!_tagged.any((x) => x.id == p.id)) _tagged = [..._tagged, p];
      _mention = null;
    });
  }

  void _replace(String clientId, Message Function(Message m) change) {
    final i = _messages.indexWhere((x) => x.clientId == clientId);
    if (i < 0) return;
    setState(() => _messages = [..._messages]..[i] = change(_messages[i]));
  }

  /// Uploads the files one after another with a progress ring, then sends
  /// the message. A retry uploads them again.
  Future<void> _sendMedia(List<StagedMedia> items, String text, {Message? retry, ReplyTo? reply}) async {
    final clientId = retry?.clientId ?? newClientId();
    _outbox[clientId] = items;
    final me = Person(id: social.me, name: store.auth.user?.name ?? '', username: store.auth.user?.username);
    final local = Message(
      id: retry?.id ?? -DateTime.now().microsecondsSinceEpoch,
      conversationId: id,
      sender: me,
      kind: 'media',
      text: text,
      attachment: Attachment({
        'type': 'media',
        'items': [for (final s in items) s.local.json],
      }),
      clientId: clientId,
      createdAt: retry?.createdAt ?? DateTime.now(),
      deleted: false,
      pending: 'sending',
      progress: 0,
      replyTo: retry?.replyTo ?? reply,
    );
    setState(() => _messages = _merge(_messages, [local]));
    final total = items.fold<int>(0, (n, s) => n + s.length);
    var before = 0;
    var shown = 0.0;
    try {
      final sent = <Map<String, Object?>>[];
      for (final s in items) {
        final mediaId = await social.upload(
          id,
          data: s.open(),
          length: s.length,
          onProgress: (p) {
            final all = total == 0 ? 1.0 : (before + p * s.length) / total;
            // About a hundred redraws for the whole upload.
            if (all - shown < 0.01 && all < 1) return;
            shown = all;
            if (mounted) _replace(clientId, (m) => m.copyWith(pending: 'sending', progress: all));
          },
        );
        before += s.length;
        sent.add({'id': mediaId, 'width': ?s.width, 'height': ?s.height, 'duration': ?s.duration});
      }
      final m = await social.send(
        id,
        text: text.isEmpty ? null : text,
        attachment: {'type': 'media', 'items': sent},
        clientId: clientId,
        replyTo: local.replyTo?.id,
      );
      _outbox.remove(clientId);
      if (mounted) setState(() => _messages = _merge(_messages, [m]));
    } catch (e) {
      if (!mounted) return;
      _replace(clientId, (m) => m.copyWith(pending: 'failed'));
      toast(context, e is SocialError ? e.message : 'That could not be sent. Tap it to try again.');
    }
  }

  /// Photos and videos from the phone's library, up to ten at a time.
  Future<void> _pickMedia() async {
    if (_picking) return;
    final room = maxMediaItems - _staged.length;
    if (room <= 0) {
      toast(context, 'Send up to $maxMediaItems photos or videos at once');
      return;
    }
    _picking = true;
    try {
      final files = await ImagePicker().pickMultipleMedia(
        imageQuality: 90,
        maxWidth: 2560,
        maxHeight: 2560,
        limit: room >= 2 ? room : null,
      );
      if (files.isEmpty || !mounted) return;
      final added = <StagedMedia>[];
      for (final f in files.take(room)) {
        final problem = await _stage(f, added);
        if (problem != null && mounted) toast(context, problem);
      }
      if (mounted && added.isNotEmpty) setState(() => _staged = [..._staged, ...added]);
      if (files.length > room && mounted) toast(context, 'Send up to $maxMediaItems photos or videos at once');
    } catch (_) {
      if (mounted) toast(context, 'Your photos could not be opened. Check that Swoopsy may use them.');
    } finally {
      _picking = false;
    }
  }

  static const _videoTypes = {'mp4', 'mov', 'm4v', 'webm', '3gp'};
  static const _imageLimit = 15 * 1024 * 1024;
  static const _videoLimit = 100 * 1024 * 1024;

  /// Reads one picked file; returns a reason when it can't be sent.
  Future<String?> _stage(XFile f, List<StagedMedia> into) async {
    final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : '';
    final video = (f.mimeType?.startsWith('video/') ?? false) || _videoTypes.contains(ext);
    final length = await f.length();
    if (video) {
      if (length > _videoLimit) return 'Videos can be up to 100 MB';
      int? w, h, secs;
      final c = VideoPlayerController.file(File(f.path));
      try {
        await c.initialize().timeout(const Duration(seconds: 8));
        w = c.value.size.width.round();
        h = c.value.size.height.round();
        secs = c.value.duration.inSeconds;
      } catch (_) {
      } finally {
        unawaited(c.dispose());
      }
      into.add(
        StagedMedia(
          kind: 'video',
          length: length,
          open: f.openRead,
          path: f.path,
          width: w != null && w > 0 ? w : null,
          height: h != null && h > 0 ? h : null,
          duration: secs != null && secs > 0 ? secs : null,
        ),
      );
      return null;
    }
    if (length > _imageLimit) return 'Photos can be up to 15 MB';
    if (ext == 'heic' || ext == 'heif') return 'HEIC photos can\'t be sent yet. Pick a JPEG or PNG.';
    final bytes = await f.readAsBytes();
    int? w, h;
    try {
      final img = await decodeImageFromList(bytes);
      w = img.width;
      h = img.height;
      img.dispose();
    } catch (_) {
      return '${f.name} is not a photo Swoopsy can send';
    }
    into.add(
      StagedMedia(
        kind: ext == 'gif' ? 'gif' : 'image',
        length: bytes.length,
        open: () => Stream.value(bytes),
        bytes: bytes,
        width: w,
        height: h,
      ),
    );
    return null;
  }

  /// GIFs from GIPHY, or a GIF file when search is off.
  Future<void> _pickGif() async {
    final choice = await gifSheet(context, social);
    if (choice == null || !mounted) return;
    switch (choice) {
      case PickedGif(:final gif):
        await _send(
          attachment: {
            'type': 'media',
            'items': [
              {
                'source': 'giphy',
                'kind': 'gif',
                'url': gif.url,
                'width': ?gif.width,
                'height': ?gif.height,
                'title': gif.title,
              },
            ],
          },
        );
      case GifFromFile():
        final file = await FilePicker.pickFile(
          dialogTitle: 'Choose a GIF',
          type: FileType.custom,
          allowedExtensions: const ['gif'],
        );
        if (file == null || !mounted) return;
        final bytes = await file.readAsBytes();
        if (bytes.length > _imageLimit) {
          if (mounted) toast(context, 'GIFs can be up to 15 MB');
          return;
        }
        int? w, h;
        try {
          final img = await decodeImageFromList(bytes);
          w = img.width;
          h = img.height;
          img.dispose();
        } catch (_) {
          if (mounted) toast(context, 'That file is not a GIF Swoopsy can send');
          return;
        }
        if (!mounted) return;
        await _sendMedia([
          StagedMedia(
            kind: 'gif',
            length: bytes.length,
            open: () => Stream.value(bytes),
            bytes: bytes,
            width: w,
            height: h,
          ),
        ], '');
    }
  }

  Future<void> _call({required bool video}) async {
    try {
      await store.calls.start(widget.conversationId, video: video);
    } on SocialError catch (e) {
      if (mounted) toast(context, e.message);
    } catch (_) {
      if (mounted) toast(context, 'Couldn\'t start the call. Try again.');
    }
  }

  /// Adds, changes or removes your reaction, shown at once.
  Future<void> _react(Message m, String emoji) async {
    if (m.pending != null || m.deleted || m.kind == 'system' || m.kind == 'call' || _conversation?.canSend == false) return;
    final before = m.reactions;
    setState(() => _messages = [
      for (final x in _messages) x.id == m.id ? x.copyWith(reactions: Reaction.toggled(before, social.me, emoji)) : x,
    ]);
    try {
      final updated = await social.react(m.id, emoji);
      if (mounted) setState(() => _messages = _merge(_messages, [updated]));
    } catch (e) {
      if (!mounted) return;
      setState(() => _messages = [for (final x in _messages) x.id == m.id ? x.copyWith(reactions: before) : x]);
      toast(context, e is SocialError ? e.message : 'Your reaction was not saved. Try again.');
    }
  }

  Future<void> _attach() async {
    final what = await chooseOption<String>(
      context,
      title: 'Send from your library',
      options: const [
        Option('post', Icons.play_circle_outline_rounded, 'A post', 'Pick one of your saves'),
        Option('folder', Icons.folder_outlined, 'A folder', 'Friends who can see it open it here'),
      ],
    );
    if (what == null || !mounted) return;
    if (what == 'folder') {
      final f = await _pickFolder();
      if (f == null || !mounted) return;
      await _send(
        attachment: {
          'type': 'folder',
          'ownerId': social.me,
          'folderId': f.id,
          'name': f.name,
          'emoji': f.emoji,
          'color': f.color,
        },
      );
    } else {
      final p = await _pickPost();
      if (p != null && mounted) await _send(attachment: postAttachment(p));
    }
  }

  Future<Folder?> _pickFolder() => showModalBottomSheet<Folder>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
      child: ListView(
        shrinkWrap: true,
        children: [
          const SheetHeader(title: 'Send a folder', subtitle: 'Only friends you share it with can open it.'),
          for (final f in store.folders)
            if (f.count > 0)
              ListTile(
                leading: FolderAvatar(emoji: f.emoji, color: f.color, size: 40),
                title: Text(f.name),
                trailing: Text('${f.count}'),
                onTap: () => Navigator.pop(sheet, f),
              ),
        ],
      ),
    ),
  );

  Future<Post?> _pickPost() async {
    final posts = await store.repo.posts(limit: 200);
    if (!mounted) return null;
    return showModalBottomSheet<Post>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => _PostPicker(posts: posts),
    );
  }

  Future<void> _menu(String v) async {
    final c = _conversation;
    if (c == null) return;
    switch (v) {
      case 'members':
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => _MembersSheet(store: store, conversationId: id),
        );
      case 'rename':
        final t = await promptText(context, title: 'Rename group', initial: c.title, confirmLabel: 'Rename');
        if (t != null && mounted)
          await guarded(context, () => social.manage('rename', {'conversationId': id, 'title': t.trim()}));
      case 'photo':
        try {
          // Made small on the phone: a group photo never needs more.
          final file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 640, maxHeight: 640, imageQuality: 85);
          if (file == null || !mounted) return;
          final bytes = await file.readAsBytes();
          if (!mounted) return;
          await guarded(context, () => social.manage('photo', {'conversationId': id, 'image': base64Encode(bytes)}));
        } catch (_) {
          if (mounted) toast(context, 'That photo could not be used. Try another one.');
        }
      case 'removePhoto':
        await guarded(context, () => social.manage('photo/remove', {'conversationId': id}));
      case 'leave':
        final ok = await confirm(
          context,
          title: 'Leave "${c.titleFor(social.me)}"?',
          message: 'You stop getting its messages. Someone in the group can add you back.',
          confirmLabel: 'Leave',
          destructive: true,
        );
        if (!ok || !mounted) return;
        final done = await guarded(context, () => social.manage('leave', {'conversationId': id}));
        if (mounted && (done != null || _conversation == null)) Navigator.of(context).pop();
    }
  }

  bool _canReplyTo(Message m) =>
      m.pending == null && !m.deleted && m.kind != 'system' && m.kind != 'call' && m.id > 0 && _conversation?.canSend != false;

  void _startReply(Message m) {
    if (!_canReplyTo(m)) return;
    setState(() => _replying = m);
    _input.requestFocus();
  }

  /// Scrolls to the answered message and makes it light up.
  Future<void> _showMessage(int messageId) async {
    final ctx = _tileKeys[messageId]?.currentContext;
    if (ctx == null) {
      final loaded = _messages.any((m) => m.id == messageId);
      toast(context, loaded ? 'Scroll up to see that message' : 'That message is further back in the chat');
      return;
    }
    await Scrollable.ensureVisible(ctx, alignment: 0.4, duration: const Duration(milliseconds: 300));
    if (!mounted) return;
    setState(() => _flash = messageId);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (mounted && _flash == messageId) setState(() => _flash = null);
  }

  Future<void> _messageActions(Message m) async {
    final mine = m.sender?.id == social.me;
    if (m.pending == 'failed') {
      final files = _outbox[m.clientId];
      // Photos and videos whose files are gone (the chat was closed) can't be sent again.
      final canRetry = m.kind != 'media' || files != null;
      final retry =
          canRetry &&
          await confirm(context, title: 'Not sent', message: 'Try sending it again?', confirmLabel: 'Retry');
      if (retry) {
        if (files != null) {
          await _sendMedia(files, m.text, retry: m);
        } else {
          await _send(retry: m);
        }
      } else if (mounted) {
        _outbox.remove(m.clientId);
        setState(() => _messages = _messages.where((x) => x.clientId != m.clientId).toList());
      }
      return;
    }
    if (m.deleted || m.pending != null || m.kind == 'system' || m.kind == 'call') return;
    final canDelete = mine;
    final canReact = _conversation?.canSend != false;
    if (!canDelete && !canReact) return;
    final choice = await messageSheet(
      context,
      canReact: canReact,
      current: m.reactionOf(social.me),
      actions: [
        if (_canReplyTo(m)) const Option('reply', Icons.reply_rounded, 'Reply', 'Answer this message'),
        if (canDelete)
          const Option('delete', Icons.delete_outline_rounded, 'Delete', 'Removes it for everyone', destructive: true),
      ],
    );
    if (choice == null || !mounted) return;
    if (choice is ReactWith) {
      await _react(m, choice.emoji);
      return;
    }
    if (choice is MessageAction && choice.name == 'reply') {
      _startReply(m);
      return;
    }
    final ok = await confirm(
      context,
      title: 'Delete this message?',
      message: 'It is removed for everyone in the chat.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (ok && mounted) await guarded(context, () => social.deleteMessage(m.id));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([social, store.calls]),
      builder: (context, _) {
        final c = _conversation;
        final others = c?.others(social.me) ?? const <Person>[];
        // A group call going on here that you are not in: offer to join it.
        final groupCall = c != null && c.isGroup ? store.calls.groupCalls[c.id] : null;
        final joinable = groupCall != null && store.calls.id != groupCall['id'];
        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: InkWell(
              borderRadius: BorderRadius.circular(radiusSm),
              onTap: c != null && !c.isGroup && others.isNotEmpty ? () => showProfile(context, store, others.first.id) : null,
              child: Row(
              children: [
                c != null ? ChatAvatar(conversation: c, me: social.me, size: 36) : AvatarStack(people: others, size: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c?.titleFor(social.me) ?? 'Chat', maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (c != null)
                        Text(
                          c.isGroup
                              ? '${c.members.length} people'
                              : (others.isNotEmpty && others.first.username != null ? '@${others.first.username}' : ''),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            ),
            actions: [
              if (c != null && c.isGroup)
                PopupMenuButton<String>(
                  onSelected: _menu,
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'members', child: Text('People')),
                    if (c.role == 'admin') ...[
                      const PopupMenuItem(value: 'rename', child: Text('Rename')),
                      PopupMenuItem(value: 'photo', child: Text(c.photo == null ? 'Add group photo' : 'Change group photo')),
                      if (c.photo != null) const PopupMenuItem(value: 'removePhoto', child: Text('Remove group photo')),
                    ],
                    const PopupMenuItem(value: 'leave', child: Text('Leave group')),
                  ],
                ),
              if (c != null && others.isNotEmpty && c.canSend) ...[
                IconButton(
                  tooltip: c.isGroup ? 'Group voice call' : 'Voice call ${others.first.displayName}',
                  icon: const Icon(Icons.call_outlined),
                  onPressed: store.calls.inCall ? null : () => _call(video: false),
                ),
                IconButton(
                  tooltip: c.isGroup ? 'Group video call' : 'Video call ${others.first.displayName}',
                  icon: const Icon(Icons.videocam_outlined),
                  onPressed: store.calls.inCall ? null : () => _call(video: true),
                ),
              ],
              if (c != null && !c.isGroup && others.isNotEmpty)
                PopupMenuButton<String>(
                  onSelected: (_) => blockFlow(context, store, others.first),
                  itemBuilder: (_) => [PopupMenuItem(value: 'block', child: Text('Block ${others.first.displayName}'))],
                ),
            ],
          ),
          body: Column(
            children: [
              if (joinable)
                Material(
                  color: const Color(0xFF30A46C).withValues(alpha: 0.14),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                    child: Row(
                      children: [
                        Icon(groupCall['video'] == true ? Icons.videocam_outlined : Icons.call_outlined, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Group ${groupCall['video'] == true ? 'video' : 'voice'} call · '
                            '${(groupCall['participants'] as List?)?.length ?? 1} in it',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        FilledButton(
                          onPressed: store.calls.inCall ? null : () => _call(video: groupCall['video'] == true),
                          child: const Text('Join'),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null && _messages.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!),
                            TextButton(onPressed: _load, child: const Text('Try again')),
                          ],
                        ),
                      )
                    : _list(c),
              ),
              if (c != null && !c.canSend)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      c.isGroup
                          ? 'You are no longer in this group.'
                          : 'You can message each other again once you are friends.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                )
              else
                _composer(scheme),
            ],
          ),
        );
      },
    );
  }

  Widget _composer(ColorScheme scheme) => SafeArea(
    top: false,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_replying != null)
          ReplyBar(
            quote: ReplyTo.of(_replying!),
            me: social.me,
            onClose: () => setState(() => _replying = null),
          ),
        if (_staged.isNotEmpty)
          StagedTray(items: _staged, onRemove: (i) => setState(() => _staged = [..._staged]..removeAt(i))),
        if (_suggestions() case final people when people.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final p in people)
                  ListTile(
                    dense: true,
                    leading: PersonAvatar(person: p, size: 32),
                    title: Text(p.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: p.username == null ? null : Text('@${p.username}'),
                    onTap: () => _pickMention(p),
                  ),
              ],
            ),
          ),
        Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 8, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            tooltip: 'Send a post or folder',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add_circle_outline_rounded),
            onPressed: _attach,
          ),
          IconButton(
            tooltip: 'Send photos or videos',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.photo_library_outlined),
            onPressed: _pickMedia,
          ),
          IconButton(
            tooltip: 'Send a GIF',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.gif_box_outlined),
            onPressed: _pickGif,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: TextField(
              controller: _text,
              focusNode: _input,
              minLines: 1,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: _staged.isEmpty ? 'Message' : 'Add a caption',
                isDense: true,
                filled: true,
                fillColor: scheme.surfaceContainerHigh,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              ),
              onChanged: (v) {
                if (v.trim().isNotEmpty) social.sendTyping(id);
              },
              onSubmitted: (_) => _sendText(),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            tooltip: 'Send',
            onPressed: _text.text.trim().isEmpty && _staged.isEmpty ? null : _sendText,
            icon: const Icon(Icons.send_rounded),
          ),
        ],
      ),
        ),
      ],
    ),
  );

  Widget _list(Conversation? c) {
    // Newest at the bottom: a reversed list keeps the view pinned there.
    final items = _messages.reversed.toList();
    // Someone writing: a bubble with moving dots below the newest message.
    final typing = social.typingIn(id);
    final extra = typing.isEmpty ? 0 : 1;
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      itemCount: items.length + 1 + extra,
      itemBuilder: (context, i) {
        if (extra == 1 && i == 0) return TypingBubble(people: typing, group: c?.isGroup == true);
        i -= extra;
        if (i == items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: _more
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      c?.isGroup == true ? 'The start of this group.' : 'The start of your chat.',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
            ),
          );
        }
        final m = items[i];
        final older = i + 1 < items.length ? items[i + 1] : null;
        final newDay = older == null || _day(older.createdAt) != _day(m.createdAt);
        final sameSender = older != null && !newDay && older.sender?.id == m.sender?.id && older.kind != 'system' && older.kind != 'call';
        return Column(
          children: [
            if (newDay)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(_day(m.createdAt), style: Theme.of(context).textTheme.labelSmall),
              ),
            SwipeToReply(
              key: m.id > 0 && m.pending == null ? _tileKeys.putIfAbsent(m.id, GlobalKey.new) : null,
              enabled: _canReplyTo(m),
              onReply: () => _startReply(m),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                decoration: BoxDecoration(
                  color: _flash == m.id ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.14) : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: _MessageTile(
                  store: store,
                  message: m,
                  receipt: c?.receiptOf(m) ?? Receipt.sent,
                  showName: c?.isGroup == true && !sameSender,
                  onLongPress: () => _messageActions(m),
                  onReact: c?.canSend == false ? null : (e) => _react(m, e),
                  onQuoteTap: m.replyTo == null || m.replyTo!.deleted ? null : () => _showMessage(m.replyTo!.id),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    required this.store,
    required this.message,
    required this.receipt,
    required this.showName,
    required this.onLongPress,
    this.onReact,
    this.onQuoteTap,
  });
  final Store store;
  final Message message;
  final Receipt receipt;
  final bool showName;
  final VoidCallback onLongPress;

  /// Null where you can't react (you left the group, or are no longer friends).
  final void Function(String emoji)? onReact;

  /// Shows the message this one answers.
  final VoidCallback? onQuoteTap;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final scheme = Theme.of(context).colorScheme;
    if (m.kind == 'call') return CallLogRow(store: store, message: m);
    if (m.kind == 'system') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          '${m.sender?.id == store.social.me ? 'You' : personName(m.sender)} ${m.text}',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    final mine = m.sender?.id == store.social.me;
    final maxW = MediaQuery.sizeOf(context).width * 0.78;
    Widget body;
    if (m.deleted) {
      body = Text(
        'Message deleted',
        style: TextStyle(fontStyle: FontStyle.italic, color: scheme.onSurfaceVariant),
      );
    } else if (m.kind == 'media' && m.attachment != null) {
      final items = m.attachment!.media;
      body = Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          MediaGrid(
            items: items,
            maxWidth: maxW,
            progress: m.pending == 'sending' ? (m.progress ?? 0) : null,
            onOpen: (i) => openMediaViewer(context, items, i),
          ),
          if (m.text.trim().isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: mine ? scheme.primary : scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(18),
              ),
              child: LinkText(
                m.text,
                mentions: mentionsIn(store, m),
                style: TextStyle(color: mine ? scheme.onPrimary : scheme.onSurface, fontSize: 15),
              ),
            ),
        ],
      );
    } else if (m.attachment != null) {
      body = AttachmentCard(store: store, attachment: m.attachment!, mine: mine);
    } else {
      body = LinkText(
        m.text,
        mentions: mentionsIn(store, m),
        style: TextStyle(color: mine ? scheme.onPrimary : scheme.onSurface, fontSize: 15),
      );
    }
    final preview = m.deleted || m.attachment != null ? null : m.preview;
    // A message that is only the link shows just its card, like Instagram.
    final cardOnly = preview != null && RegExp(r'^https?://\S+$').hasMatch(m.text.trim());
    final bubble = m.attachment != null && !m.deleted
        ? body
        : preview != null
        ? Column(
            crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!cardOnly)
                Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color: mine ? scheme.primary : scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: body,
                ),
              LinkPreviewCard(store: store, preview: preview, mine: mine),
            ],
          )
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: m.deleted ? Colors.transparent : (mine ? scheme.primary : scheme.surfaceContainerHigh),
              border: m.deleted ? Border.all(color: scheme.outlineVariant) : null,
              borderRadius: BorderRadius.circular(18),
            ),
            child: body,
          );
    return Padding(
      padding: EdgeInsets.only(top: showName ? 8 : 2, bottom: 2),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: Column(
                crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                children: [
                  if (showName && !mine)
                    Padding(
                      padding: const EdgeInsets.only(left: 12, bottom: 2),
                      child: Text(personName(m.sender), style: Theme.of(context).textTheme.labelSmall),
                    ),
                  if (m.replyTo != null && !m.deleted)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: QuoteBox(quote: m.replyTo!, me: store.social.me, onTap: onQuoteTap),
                    ),
                  GestureDetector(
                    onLongPress: onLongPress,
                    onTap: m.pending == 'failed' ? onLongPress : null,
                    onDoubleTap: onReact != null && m.pending == null && !m.deleted ? () => onReact!('❤️') : null,
                    child: bubble,
                  ),
                  if (m.reactions.isNotEmpty && !m.deleted)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: ReactionChips(
                        reactions: m.reactions,
                        me: store.social.me,
                        onTap: (e) => onReact?.call(e),
                        onLongPress: onLongPress,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, left: 6, right: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          m.pending == 'sending'
                              ? 'Sending…'
                              : m.pending == 'failed'
                              ? 'Not sent · tap to retry'
                              : _time(m.createdAt),
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: m.pending == 'failed' ? scheme.error : scheme.onSurfaceVariant,
                          ),
                        ),
                        if (mine && m.pending == null && !m.deleted) ...[
                          const SizedBox(width: 4),
                          Ticks(receipt: receipt),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One tick sent, two delivered, two in the accent color read.
class Ticks extends StatelessWidget {
  const Ticks({super.key, required this.receipt});
  final Receipt receipt;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: switch (receipt) {
        Receipt.read => 'Read',
        Receipt.delivered => 'Delivered',
        Receipt.sent => 'Sent',
      },
      child: Icon(
        receipt == Receipt.sent ? Icons.done_rounded : Icons.done_all_rounded,
        size: 15,
        color: receipt == Receipt.read ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );
  }
}

/// A post or folder in a chat.
/// Message text with its web links underlined and tappable.
/// The "@Name"s a message mentions, each with whether it is you.
List<({String at, bool me})> mentionsIn(Store store, Message m) {
  if (m.mentions.isEmpty) return const [];
  final c = store.social.conversations.where((x) => x.id == m.conversationId).firstOrNull;
  if (c == null) return const [];
  return [
    for (final id in m.mentions)
      if (c.members.where((p) => p.id == id).firstOrNull case final p?) (at: '@${p.displayName}', me: p.id == store.social.me),
  ];
}

class LinkText extends StatefulWidget {
  const LinkText(this.text, {super.key, this.style, this.mentions = const []});
  final String text;
  final TextStyle? style;

  /// "@Name"s to show in bold; yours also get a light background.
  final List<({String at, bool me})> mentions;

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  static final _linkRe = RegExp(r'''https?://[^\s<>"']+''', caseSensitive: false);
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
    final spans = <InlineSpan>[];
    // Longest names first, so "@Ana Lee" wins over "@Ana".
    final names = [...widget.mentions]..sort((a, b) => b.at.length.compareTo(a.at.length));
    var rest = widget.text;
    while (rest.isNotEmpty && names.isNotEmpty) {
      ({int i, ({String at, bool me}) n})? best;
      for (final n in names) {
        final i = rest.indexOf(n.at);
        if (i >= 0 && (best == null || i < best.i)) best = (i: i, n: n);
      }
      if (best == null) break;
      if (best.i > 0) _links(rest.substring(0, best.i), spans);
      final color = widget.style?.color ?? Theme.of(context).colorScheme.onSurface;
      spans.add(
        TextSpan(
          text: best.n.at,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            backgroundColor: best.n.me ? color.withValues(alpha: 0.16) : null,
          ),
        ),
      );
      rest = rest.substring(best.i + best.n.at.length);
    }
    final plain = spans.isEmpty;
    if (rest.isNotEmpty) _links(rest, spans);
    if (plain && spans.length == 1 && spans.first is TextSpan && (spans.first as TextSpan).recognizer == null) {
      return Text(widget.text, style: widget.style);
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }

  /// Plain text with its links made tappable.
  void _links(String text, List<InlineSpan> spans) {
    var last = 0;
    for (final m in _linkRe.allMatches(text)) {
      final url = m[0]!.replaceFirst(RegExp(r'[).,!?:;]+$'), '');
      if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start)));
      final tap = TapGestureRecognizer()..onTap = () => openUrl(context, url);
      _taps.add(tap);
      spans.add(
        TextSpan(
          text: url,
          recognizer: tap,
          style: const TextStyle(decoration: TextDecoration.underline),
        ),
      );
      last = m.start + url.length;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
  }
}

/// A link's preview in a chat: a big picture with the author on top for
/// posts (like Instagram), a smaller card with the page title for other sites.
class LinkPreviewCard extends StatelessWidget {
  const LinkPreviewCard({super.key, required this.store, required this.preview, required this.mine});
  final Store store;
  final LinkPreview preview;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final platform = p.platform == null ? null : Platform2.parse(p.platform);
    final tall = platform == Platform2.instagram || platform == Platform2.tiktok || platform == Platform2.pinterest;
    final heading = p.author != null ? '@${p.author}' : (p.title ?? p.site ?? '');
    return Container(
      width: 260,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: mine ? scheme.primary.withValues(alpha: 0.5) : scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openUrl(context, p.url),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (platform != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    PlatformBadge(platform, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(p.site ?? platform.label, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
            if (p.image != null)
              AspectRatio(
                aspectRatio: tall ? 4 / 5 : (platform != null ? 16 / 9 : 1.91),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PostImage(url: p.image, platform: platform),
                    if (p.photos > 1) Positioned(right: 8, bottom: 8, child: PhotoCount(p.photos)),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (platform == null && p.site != null)
                    Text(
                      p.site!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  if (platform == null && p.title != null)
                    Text(p.title!, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (p.description != null)
                    Text(
                      p.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontSize: 13),
                    ),
                  if (platform != null && !mine)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                        label: const Text('Save'),
                        onPressed: () => saveCopyFlow(
                          context,
                          store,
                          url: p.url,
                          platform: p.platform,
                          author: p.author,
                          authorName: p.author != null ? '@${p.author}' : p.title,
                          caption: p.description,
                          thumbnail: p.image,
                        ),
                      ),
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

class AttachmentCard extends StatelessWidget {
  const AttachmentCard({super.key, required this.store, required this.attachment, required this.mine});
  final Store store;
  final Attachment attachment;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final a = attachment;
    final scheme = Theme.of(context).colorScheme;
    final card = BoxDecoration(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: mine ? scheme.primary.withValues(alpha: 0.5) : scheme.outlineVariant),
    );
    if (a.type == 'folder') {
      final ownerId = a.str('ownerId') ?? '';
      final folderId = a.str('folderId') ?? '';
      return Container(
        width: 280,
        decoration: card,
        child: ListTile(
          leading: FolderAvatar(
            emoji: a.str('emoji') ?? '📁',
            color: (a.json['color'] as num?)?.toInt() ?? 0,
            size: 40,
          ),
          title: Text(a.str('name') ?? 'Folder', maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: const Text('Folder'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SharedFolderScreen(store: store, ownerId: ownerId, folderId: folderId),
            ),
          ),
        ),
      );
    }
    final url = a.str('url') ?? '';
    final title = (a.str('title') ?? a.str('description') ?? '').trim();
    final platform = Platform2.parse(a.str('platform'));
    return Container(
      width: 280,
      decoration: card,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openUrl(context, url),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PostThumb(url: a.str('thumbnail'), platform: platform, size: 72),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.isEmpty ? (a.str('author') ?? url) : title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (a.str('author') != null && title.isNotEmpty)
                      Text(
                        a.str('author')!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
                        icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                        label: const Text('Save'),
                        onPressed: () => saveCopyFlow(
                          context,
                          store,
                          url: url,
                          platform: a.str('platform'),
                          authorName: a.str('author'),
                          caption: a.str('title'),
                          thumbnail: a.str('thumbnail'),
                        ),
                      ),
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

class _PostPicker extends StatefulWidget {
  const _PostPicker({required this.posts});
  final List<Post> posts;
  @override
  State<_PostPicker> createState() => _PostPickerState();
}

class _PostPickerState extends State<_PostPicker> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase();
    final shown = widget.posts
        .where((p) {
          if (q.isEmpty) return true;
          return [p.caption, p.aiDescription, p.author, p.authorName].any((s) => (s ?? '').toLowerCase().contains(q));
        })
        .take(80)
        .toList();
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetHeader(title: 'Send a post'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: 'Search your saves',
                ),
                onChanged: (v) => setState(() => _q = v.trim()),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final p in shown)
                    ListTile(
                      leading: PostThumb(url: p.thumbnailUrl, platform: p.platform, size: 48, radius: 10),
                      title: Text(
                        (p.caption ?? p.aiDescription ?? p.url).replaceAll(RegExp(r'\s+'), ' '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: (p.authorName ?? p.author) == null ? null : Text(p.authorName ?? '@${p.author}'),
                      onTap: () => Navigator.pop(context, p),
                    ),
                  if (shown.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('No saves match.')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MembersSheet extends StatelessWidget {
  const _MembersSheet({required this.store, required this.conversationId});
  final Store store;
  final String conversationId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.social,
    builder: (context, _) {
      final social = store.social;
      final c = social.conversations.where((x) => x.id == conversationId).firstOrNull;
      if (c == null) return const SizedBox(height: 120);
      final admin = c.role == 'admin';
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: ListView(
          shrinkWrap: true,
          children: [
            SheetHeader(title: 'People · ${c.members.length}'),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person_add_alt_1_rounded)),
              title: const Text('Add friends'),
              onTap: () async {
                final picked = await pickFriends(
                  context,
                  store,
                  title: 'Add to ${c.titleFor(social.me)}',
                  confirm: 'Add',
                  exclude: {for (final m in c.members) m.id},
                );
                if (picked == null || picked.isEmpty || !context.mounted) return;
                await guarded(
                  context,
                  () => social.manage('add', {
                    'conversationId': c.id,
                    'userIds': [for (final p in picked) p.id],
                  }),
                );
              },
            ),
            for (final m in c.members)
              ListTile(
                leading: PersonAvatar(person: m, store: store),
                title: Text(m.id == social.me ? '${m.displayName} (you)' : m.displayName),
                subtitle: Text([if (m.username != null) '@${m.username}', if (m.role == 'admin') 'Admin'].join(' · ')),
                trailing: admin && m.id != social.me
                    ? IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(Icons.remove_circle_outline_rounded),
                        onPressed: () async {
                          final ok = await confirm(
                            context,
                            title: 'Remove ${m.displayName}?',
                            confirmLabel: 'Remove',
                            destructive: true,
                          );
                          if (ok && context.mounted) {
                            await guarded(
                              context,
                              () => social.manage('remove', {'conversationId': c.id, 'userId': m.id}),
                            );
                          }
                        },
                      )
                    : null,
              ),
            const SizedBox(height: 16),
          ],
        ),
      );
    },
  );
}

/// "Someone is writing": their avatar and a bubble with three moving dots.
class TypingBubble extends StatefulWidget {
  const TypingBubble({super.key, required this.people, required this.group});
  final List<Person> people;
  final bool group;

  @override
  State<TypingBubble> createState() => _TypingBubbleState();
}

class _TypingBubbleState extends State<TypingBubble> with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final first = widget.people.first;
    final still = MediaQuery.disableAnimationsOf(context);
    final name = widget.people.length == 1 ? personName(first) : '${personName(first)} and ${widget.people.length - 1} more';
    return Semantics(
      liveRegion: true,
      label: '$name is writing',
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            PersonAvatar(person: first, size: 28),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.group)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 2),
                    child: Text(name, style: Theme.of(context).textTheme.labelSmall),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                  decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(18)),
                  child: AnimatedBuilder(
                    animation: _anim,
                    builder: (context, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var d = 0; d < 3; d++) ...[
                          if (d > 0) const SizedBox(width: 4),
                          _dot(scheme, still ? 0 : _lift(_anim.value - d * 0.125)),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // 0..1: how high a dot is at this point of the loop (a quick hop, then rest).
  double _lift(double t) {
    final x = t % 1.0;
    if (x > 0.6) return 0;
    return x < 0.3 ? x / 0.3 : (0.6 - x) / 0.3;
  }

  Widget _dot(ColorScheme scheme, double lift) => Transform.translate(
    offset: Offset(0, -4 * lift),
    child: Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: scheme.onSurfaceVariant.withValues(alpha: 0.45 + 0.55 * lift),
        shape: BoxShape.circle,
      ),
    ),
  );
}


/// A finished, missed or declined call, in the middle of the chat.
class CallLogRow extends StatelessWidget {
  const CallLogRow({required this.store, required this.message});
  final Store store;
  final Message message;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final scheme = Theme.of(context).colorScheme;
    final a = m.attachment?.json ?? const {};
    final video = a['video'] == true;
    final status = a['status'] as String? ?? 'ended';
    final mine = m.sender?.id == store.social.me;
    final missed = status != 'ended';
    final icon = video
        ? (missed ? Icons.missed_video_call_outlined : Icons.videocam_outlined)
        : (missed ? (mine ? Icons.call_made : Icons.call_missed) : (mine ? Icons.call_made : Icons.call_received));
    final c = store.social.conversations.where((x) => x.id == m.conversationId).firstOrNull;
    // Someone to call: the other person, or the group (while no call is going on in it).
    final canCall = c != null &&
        c.canSend &&
        c.others(store.social.me).isNotEmpty &&
        !(c.isGroup && store.calls.groupCalls.containsKey(c.id));
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: missed && !mine ? scheme.error : scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(callLabel(m, store.social.me), style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                    _time(m.createdAt),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              if (canCall)
                TextButton(
                  onPressed: () async {
                    try {
                      await store.calls.start(m.conversationId, video: video);
                    } on SocialError catch (e) {
                      if (context.mounted) toast(context, e.message);
                    } catch (_) {}
                  },
                  child: Text(c.isGroup ? 'Call' : 'Call back'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
