import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'auth.dart';

/// What other people see of an account (never the email).
class Person {
  const Person({required this.id, required this.name, this.username, this.role, this.state, this.avatar});
  final String id;
  final String name;
  final String? username;

  /// Full address of their profile photo, or null.
  final String? avatar;

  /// The server photos are served from; set by [Social].
  static String serverBase = '';
  static String? photoUrl(Object? path) {
    if (path is! String || path.isEmpty) return null;
    return path.startsWith('http') ? path : '$serverBase$path';
  }

  /// In a group chat ('admin' / 'member') or a shared folder ('viewer' / 'editor').
  final String? role;

  /// Only in search results: none, outgoing, incoming or friends.
  final String? state;

  String get displayName => name.isNotEmpty ? name : (username != null ? '@$username' : 'Swoopsy user');
  String get initial {
    final s = displayName.replaceFirst('@', '');
    return s.isEmpty ? '?' : s.substring(0, 1).toUpperCase();
  }

  static Person? maybe(Object? j) => j is Map<String, dynamic> ? Person.fromJson(j) : null;

  factory Person.fromJson(Map<String, dynamic> j) => Person(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    username: j['username'] as String?,
    role: j['role'] as String?,
    state: j['state'] as String?,
    avatar: photoUrl(j['avatar']),
  );
}

String personName(Person? p) => p?.displayName ?? 'Deleted account';

enum Receipt { sent, delivered, read }

/// Someone's profile page.
class Profile {
  Profile(this.person, this.json);
  final Person person;
  final Map<String, dynamic> json;
  String get bio => json['bio'] as String? ?? '';
  String get state => json['state'] as String? ?? 'none';
  int get friends => (json['friends'] as num?)?.toInt() ?? 0;
  List<Map<String, dynamic>> get publicFolders => [
    for (final f in (json['publicFolders'] as List? ?? const [])) f as Map<String, dynamic>,
  ];
  List<ProfileFolder> get folders => [for (final f in publicFolders) ProfileFolder(f)];
  DateTime? get joinedAt => DateTime.tryParse(json['joinedAt'] as String? ?? '')?.toLocal();
}

/// A public folder on someone's profile. Covers and followers come from newer servers.
class ProfileFolder {
  ProfileFolder(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get name => json['name'] as String? ?? 'Folder';
  String get emoji => json['emoji'] as String? ?? '📁';
  int get color => (json['color'] as num?)?.toInt() ?? 0;
  int get count => (json['count'] as num?)?.toInt() ?? 0;
  int get followers => (json['followers'] as num?)?.toInt() ?? 0;
  bool get following => json['following'] == true;
  bool get shared => json['shared'] == true;
  List<String> get covers => [
    for (final c in (json['covers'] as List? ?? const []))
      if (c is String && c.startsWith('http')) c,
  ];
}

/// A post or folder sent in a chat.
class Attachment {
  const Attachment(this.json);
  final Map<String, dynamic> json;
  String get type => json['type'] as String;
  String? str(String k) => json[k] as String?;

  /// The photos, videos and GIFs of a media message.
  List<MediaItem> get media => [
    if (type == 'media')
      for (final i in (json['items'] as List? ?? const [])) MediaItem(Map<String, dynamic>.from(i as Map)),
  ];
}

/// A photo, video or GIF in a chat. `url` and `poster` are server paths,
/// full addresses for GIFs from search, or a local path while sending.
class MediaItem {
  const MediaItem(this.json);
  final Map<String, dynamic> json;
  String get kind => json['kind'] as String? ?? 'image';
  bool get isVideo => kind == 'video';
  String get url => json['url'] as String? ?? '';
  String? get poster => json['poster'] as String?;
  int? get width => (json['width'] as num?)?.toInt();
  int? get height => (json['height'] as num?)?.toInt();
  int? get duration => (json['duration'] as num?)?.toInt();
  String? get title => json['title'] as String?;

  /// Picture bytes picked on this device, shown until the upload is done.
  Uint8List? get localBytes => json['_bytes'] as Uint8List?;

  /// Width / height, kept to sensible shapes.
  double get aspect {
    final w = width, h = height;
    if (w == null || h == null || w <= 0 || h <= 0) return isVideo ? 9 / 16 : 1;
    return (w / h).clamp(0.56, 2.0);
  }
}

/// The message a reply answers, as it is now.
class ReplyTo {
  const ReplyTo({
    required this.id,
    required this.sender,
    required this.kind,
    required this.text,
    required this.attachment,
    required this.deleted,
  });
  final int id;
  final Person? sender;
  final String kind;
  final String text;
  final Attachment? attachment;
  final bool deleted;

  static ReplyTo? maybe(Object? j) {
    if (j is! Map) return null;
    final m = Map<String, dynamic>.from(j);
    return ReplyTo(
      id: (m['id'] as num).toInt(),
      sender: Person.maybe(m['sender']),
      kind: m['kind'] as String? ?? 'text',
      text: m['text'] as String? ?? '',
      attachment: m['attachment'] is Map ? Attachment(Map<String, dynamic>.from(m['attachment'] as Map)) : null,
      deleted: m['deleted'] == true,
    );
  }

  /// Made from a message on screen, before the server sends its own.
  factory ReplyTo.of(Message m) => ReplyTo(
    id: m.id,
    sender: m.sender,
    kind: m.kind,
    text: m.text,
    attachment: m.attachment,
    deleted: m.deleted,
  );
}

/// People's reactions on a message, grouped by emoji.
class Reaction {
  const Reaction(this.emoji, this.userIds);
  final String emoji;
  final List<String> userIds;

  static List<Reaction> listFrom(Object? v) => [
    for (final r in (v as List? ?? const []))
      if (r is Map && r['emoji'] is String)
        Reaction(r['emoji'] as String, [for (final u in (r['userIds'] as List? ?? const [])) u as String]),
  ];

  /// Applies your reaction locally, the way the server will.
  static List<Reaction> toggled(List<Reaction> list, String me, String emoji) {
    final before = list.where((r) => r.userIds.contains(me)).firstOrNull?.emoji;
    final out = [
      for (final r in list)
        if (r.userIds.any((u) => u != me)) Reaction(r.emoji, [for (final u in r.userIds) if (u != me) u]),
    ];
    if (before != emoji) {
      final i = out.indexWhere((r) => r.emoji == emoji);
      if (i >= 0) {
        out[i] = Reaction(emoji, [...out[i].userIds, me]);
      } else {
        out.add(Reaction(emoji, [me]));
      }
    }
    out.sort((a, b) => b.userIds.length.compareTo(a.userIds.length));
    return out;
  }
}

/// A GIF from search, ready to send.
class Gif {
  const Gif(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String? ?? '';
  String get url => json['url'] as String? ?? '';
  String get title => json['title'] as String? ?? '';
  int? get width => (json['width'] as num?)?.toInt();
  int? get height => (json['height'] as num?)?.toInt();
}

/// What the server found at the first link in a message.
class LinkPreview {
  const LinkPreview(this.json);
  final Map<String, dynamic> json;
  String get url => json['url'] as String? ?? '';
  String? get site => json['site'] as String?;
  String? get title => json['title'] as String?;
  String? get description => json['description'] as String?;
  String? get image {
    final i = json['image'];
    return i is String && i.startsWith('https://') ? i : null;
  }

  /// Set for Instagram, TikTok, YouTube, Pinterest and the other supported apps.
  String? get platform => json['platform'] as String?;
  String? get author => json['author'] as String?;
  int get photos => (json['photos'] as num?)?.toInt() ?? 0;
}

class Message {
  Message({
    required this.id,
    required this.conversationId,
    required this.sender,
    required this.kind,
    required this.text,
    required this.attachment,
    required this.clientId,
    required this.createdAt,
    required this.deleted,
    this.preview,
    this.pending,
    this.reactions = const [],
    this.progress,
    this.replyTo,
    this.mentions = const [],
  });

  final int id;
  final String conversationId;
  final Person? sender;
  final String kind;
  final String text;
  final Attachment? attachment;
  final String? clientId;
  final DateTime createdAt;
  final bool deleted;

  /// Arrives a moment after the message, as the same message sent again.
  final LinkPreview? preview;

  /// Only on this device: 'sending' or 'failed'.
  final String? pending;

  /// Grouped by emoji, most used first.
  final List<Reaction> reactions;

  /// Only on this device: how much of its photos and videos has uploaded, 0 to 1.
  final double? progress;

  /// The message this one answers, if any.
  final ReplyTo? replyTo;

  /// Group members @mentioned in it (the text holds "@Name" for each).
  final List<String> mentions;

  /// Your reaction, if any.
  String? reactionOf(String me) => reactions.where((r) => r.userIds.contains(me)).firstOrNull?.emoji;

  factory Message.fromJson(Map<String, dynamic> j) => Message(
    id: (j['id'] as num).toInt(),
    conversationId: j['conversationId'] as String,
    sender: Person.maybe(j['sender']),
    kind: j['kind'] as String,
    text: j['text'] as String? ?? '',
    attachment: j['attachment'] is Map<String, dynamic> ? Attachment(j['attachment'] as Map<String, dynamic>) : null,
    clientId: j['clientId'] as String?,
    createdAt: DateTime.parse(j['createdAt'] as String).toLocal(),
    deleted: j['deleted'] == true,
    preview: j['preview'] is Map<String, dynamic> ? LinkPreview(j['preview'] as Map<String, dynamic>) : null,
    reactions: Reaction.listFrom(j['reactions']),
    replyTo: ReplyTo.maybe(j['replyTo']),
    mentions: [for (final m in (j['mentions'] as List? ?? const [])) m as String],
  );

  Message copyWith({String? pending, List<Reaction>? reactions, double? progress}) => Message(
    id: id,
    conversationId: conversationId,
    sender: sender,
    kind: kind,
    text: text,
    attachment: attachment,
    clientId: clientId,
    createdAt: createdAt,
    deleted: deleted,
    preview: preview,
    pending: pending,
    reactions: reactions ?? this.reactions,
    progress: progress,
    replyTo: replyTo,
    mentions: mentions,
  );
}

class Conversation {
  Conversation({
    required this.id,
    required this.kind,
    required this.title,
    required this.role,
    required this.unread,
    required this.lastReadId,
    required this.updatedAt,
    required this.members,
    required this.lastMessage,
    required this.canSend,
    this.deliveredUpTo = 0,
    this.readUpTo = 0,
    this.photo,
  });

  /// Full address of the group's photo, or null (then the members' faces show).
  final String? photo;

  /// Your messages up to these ids reached everyone else's app / were read by everyone else.
  final int deliveredUpTo;
  final int readUpTo;

  /// How far your message got: sent, delivered or read.
  Receipt receiptOf(Message m) => readUpTo >= m.id
      ? Receipt.read
      : deliveredUpTo >= m.id
      ? Receipt.delivered
      : Receipt.sent;

  final String id;
  final String kind;
  final String title;
  final String role;
  final int unread;
  final int lastReadId;
  final DateTime updatedAt;
  final List<Person> members;
  final Message? lastMessage;
  final bool canSend;

  bool get isGroup => kind == 'group';

  List<Person> others(String me) => [
    for (final m in members)
      if (m.id != me) m,
  ];

  String titleFor(String me) {
    if (title.isNotEmpty) return title;
    final o = others(me);
    if (o.isEmpty) return isGroup ? 'Just you' : 'Deleted account';
    return o.map((p) => p.displayName).join(', ');
  }

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
    id: j['id'] as String,
    kind: j['kind'] as String,
    title: j['title'] as String? ?? '',
    role: j['role'] as String? ?? 'member',
    unread: (j['unread'] as num?)?.toInt() ?? 0,
    lastReadId: (j['lastReadId'] as num?)?.toInt() ?? 0,
    updatedAt: DateTime.parse(j['updatedAt'] as String).toLocal(),
    members: [for (final m in (j['members'] as List? ?? const [])) Person.fromJson(m as Map<String, dynamic>)],
    lastMessage: j['lastMessage'] is Map<String, dynamic>
        ? Message.fromJson(j['lastMessage'] as Map<String, dynamic>)
        : null,
    canSend: j['canSend'] == true,
    deliveredUpTo: (j['deliveredUpTo'] as num?)?.toInt() ?? 0,
    readUpTo: (j['readUpTo'] as num?)?.toInt() ?? 0,
    photo: Person.photoUrl(j['photo']),
  );

  Conversation copyWith({
    int? unread,
    int? lastReadId,
    Message? lastMessage,
    DateTime? updatedAt,
    int? deliveredUpTo,
    int? readUpTo,
  }) => Conversation(
    id: id,
    kind: kind,
    title: title,
    role: role,
    unread: unread ?? this.unread,
    lastReadId: lastReadId ?? this.lastReadId,
    updatedAt: updatedAt ?? this.updatedAt,
    members: members,
    lastMessage: lastMessage ?? this.lastMessage,
    canSend: canSend,
    deliveredUpTo: deliveredUpTo ?? this.deliveredUpTo,
    readUpTo: readUpTo ?? this.readUpTo,
    photo: photo,
  );
}

class SharedFolder {
  SharedFolder(this.json);
  final Map<String, dynamic> json;
  String get ownerId => json['ownerId'] as String;
  String get folderId => json['folderId'] as String;
  String get name => json['name'] as String;
  String get emoji => json['emoji'] as String? ?? '📁';
  int get color => (json['color'] as num?)?.toInt() ?? 0;
  String get role => json['role'] as String;
  Person get owner => Person.fromJson(json['owner'] as Map<String, dynamic>);
  int get count => (json['count'] as num?)?.toInt() ?? 0;
  List<String> get covers => [for (final c in (json['covers'] as List? ?? const [])) c as String];
}

/// A post in a shared folder, as the server returns it (column names).
class SharedPost {
  SharedPost(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get url => json['url'] as String;
  String? s(String k) => json[k] as String?;
  Person? get addedBy => Person.maybe(json['addedBy']);
  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(int.tryParse('${json['created_at']}') ?? 0);
}

/// A public folder in Explore.
class ExploreFolder {
  ExploreFolder(this.json);
  final Map<String, dynamic> json;
  String get ownerId => json['ownerId'] as String;
  String get folderId => json['folderId'] as String;
  String get name => json['name'] as String;
  String get emoji => json['emoji'] as String? ?? '📁';
  int get color => (json['color'] as num?)?.toInt() ?? 0;
  Person get owner => Person.fromJson(json['owner'] as Map<String, dynamic>);
  int get count => (json['count'] as num?)?.toInt() ?? 0;
  int get followers => (json['followers'] as num?)?.toInt() ?? 0;
  bool get following => json['following'] == true;
  bool get shared => json['shared'] == true;
  List<String> get covers => [for (final c in (json['covers'] as List? ?? const [])) c as String];
}

class SharedFolderView {
  SharedFolderView(Map<String, dynamic> j)
    : folder = j['folder'] as Map<String, dynamic>,
      members = [for (final m in (j['members'] as List? ?? const [])) Person.fromJson(m as Map<String, dynamic>)],
      posts = [for (final p in (j['posts'] as List? ?? const [])) SharedPost(p as Map<String, dynamic>)];
  final Map<String, dynamic> folder;
  final List<Person> members;
  final List<SharedPost> posts;
  String get role => folder['role'] as String;
  bool get isPublic => folder['public'] == true;
  bool get following => folder['following'] == true;
  String get name => folder['name'] as String;
  String get emoji => folder['emoji'] as String? ?? '📁';
  int get color => (folder['color'] as num?)?.toInt() ?? 0;
  Person get owner => Person.fromJson(folder['owner'] as Map<String, dynamic>);
}

/// One server-sent event.
class SocialEvent {
  const SocialEvent(this.type, this.data);
  final String type;
  final Map<String, dynamic> data;
}

/// Thrown with a message that can be shown as is.
class SocialError implements Exception {
  const SocialError(this.message);
  final String message;
  @override
  String toString() => message;
}

String newClientId() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(36).toRadixString(36)).join();
}

/// Friends, shared folders and chat for the signed-in account, plus one live
/// connection that says when something changed (backend/lib/hub.js).
class Social extends ChangeNotifier {
  Social(this.api, this.auth) {
    Person.serverBase = api.baseUrl;
  }
  final Api api;
  final Auth auth;

  List<Person> friends = const [];
  List<Person> incoming = const [];
  List<Person> outgoing = const [];
  List<Conversation> conversations = const [];
  List<SharedFolder> shared = const [];

  /// How many people each of your folders is shared with.
  Map<String, int> sharedByMe = const {};

  /// Your public folders and how many people follow each.
  Map<String, int> publicMine = const {};
  List<Person> blocked = const [];
  bool loaded = false;
  bool live = false;

  /// Set by the store: pull the library now (a friend changed a shared folder).
  VoidCallback? onSync;

  final _events = StreamController<SocialEvent>.broadcast();
  Stream<SocialEvent> get events => _events.stream;

  StreamSubscription<String>? _sub;
  Completer<void>? _ended;
  int _retry = 0;
  bool _wanted = false;

  /// Bumped on every connect, so a loop left over from before a quick
  /// disconnect/connect stops instead of running beside the new one.
  int _generation = 0;

  int get requests => incoming.length;
  int get unread => conversations.fold(0, (n, c) => n + c.unread);
  String get me => auth.user?.id ?? '';

  String stateOf(String id) {
    if (friends.any((f) => f.id == id)) return 'friends';
    if (incoming.any((f) => f.id == id)) return 'incoming';
    if (outgoing.any((f) => f.id == id)) return 'outgoing';
    return 'none';
  }

  /// A server call that throws [SocialError] with a message for the screen.
  Future<Map<String, dynamic>> call(String path, {Map<String, Object?>? body, bool get = false}) async {
    final token = auth.token;
    Person.serverBase = api.baseUrl;
    try {
      return await api.call(path, body: body, get: get, token: token);
    } on Unreachable {
      throw const SocialError('Can\'t reach the Swoopsy server. Check your connection and try again.');
    } on ApiError catch (e) {
      // Only if it is still the same session: an answer for an account that
      // has since signed out must not sign out the next one.
      if (e.signedOut && token != null && auth.token == token) await auth.sessionExpired();
      throw SocialError(e.message);
    }
  }

  List<Person> _people(Object? list) => [
    for (final p in (list as List? ?? const [])) Person.fromJson(p as Map<String, dynamic>),
  ];

  Future<void> refreshFriends() async {
    final j = await call('/v1/friends', get: true);
    friends = _people(j['friends']);
    incoming = _people(j['incoming']);
    outgoing = _people(j['outgoing']);
    notifyListeners();
  }

  Future<void> refreshConversations() async {
    final j = await call('/v1/chat/conversations', get: true);
    conversations = [for (final c in (j['conversations'] as List)) Conversation.fromJson(c as Map<String, dynamic>)];
    notifyListeners();
  }

  Future<void> refreshShared() async {
    final j = await call('/v1/share/folders', get: true);
    shared = [for (final s in (j['shared'] as List)) SharedFolder(s as Map<String, dynamic>)];
    sharedByMe = {for (final e in (j['mine'] as Map<String, dynamic>).entries) e.key: (e.value as num).toInt()};
    publicMine = {
      for (final e in ((j['public'] as Map<String, dynamic>?) ?? const {}).entries) e.key: (e.value as num).toInt(),
    };
    notifyListeners();
  }

  /// Everything at once; quiet when offline.
  Future<void> refresh() async {
    if (!auth.hasAccount) return;
    try {
      await Future.wait([refreshFriends(), refreshConversations(), refreshShared()]);
      loaded = true;
      notifyListeners();
    } catch (_) {}
  }

  Future<List<Person>> search(String query) async =>
      _people((await call('/v1/friends/search', body: {'query': query}))['people']);

  Future<String> request({String? userId, String? code, String? username}) async {
    final j = await call('/v1/friends/request', body: {'userId': ?userId, 'code': ?code, 'username': ?username});
    await refreshFriends();
    return j['state'] as String;
  }

  Future<void> respond(String userId, bool accept) async {
    await call('/v1/friends/respond', body: {'userId': userId, 'accept': accept});
    await refreshFriends();
  }

  Future<void> unfriend(String userId) async {
    await call('/v1/friends/remove', body: {'userId': userId});
    await Future.wait([refreshFriends(), refreshShared(), refreshConversations()]);
  }

  Future<void> setUsername(String username) async {
    await call('/v1/social/username', body: {'username': username});
    await auth.refresh();
  }

  Future<void> resetInvite() async {
    await call('/v1/social/invite/reset');
    await auth.refresh();
  }

  Future<Person> lookupInvite(String code) async =>
      Person.fromJson((await call('/v1/social/invite', body: {'code': code}))['person'] as Map<String, dynamic>);

  // Shared folders.
  Future<List<Person>> folderMembers(String folderId) async =>
      _people((await call('/v1/share/members', body: {'folderId': folderId}))['members']);

  Future<List<Person>> setMember(String folderId, String userId, String? role) async {
    final j = await call('/v1/share/set', body: {'folderId': folderId, 'userId': userId, 'role': role});
    unawaited(refreshShared().catchError((_) {}));
    return _people(j['members']);
  }

  Future<SharedFolderView> sharedPosts(String ownerId, String folderId) async =>
      SharedFolderView(await call('/v1/share/posts', body: {'ownerId': ownerId, 'folderId': folderId}));

  Future<bool> addToShared(String ownerId, String folderId, Map<String, Object?> post) async {
    final j = await call('/v1/share/add', body: {'ownerId': ownerId, 'folderId': folderId, 'post': post});
    return j['existing'] == true;
  }

  Future<void> removeFromShared(String ownerId, String folderId, String postId) =>
      call('/v1/share/remove', body: {'ownerId': ownerId, 'folderId': folderId, 'postId': postId});

  Future<void> leaveShared(String ownerId, String folderId) async {
    await call('/v1/share/leave', body: {'ownerId': ownerId, 'folderId': folderId});
    await refreshShared();
  }

  // Public folders and Explore.
  Future<void> setPublic(String folderId, bool on) async {
    await call('/v1/share/public', body: {'folderId': folderId, 'public': on});
    await refreshShared();
  }

  Future<(List<ExploreFolder>, bool)> explore({String sort = 'new', String query = '', int offset = 0}) async {
    final j = await call('/v1/explore', body: {'sort': sort, 'query': query, 'offset': offset});
    return ([for (final f in (j['folders'] as List)) ExploreFolder(f as Map<String, dynamic>)], j['more'] == true);
  }

  Future<void> follow(String ownerId, String folderId, bool on) async {
    await call(on ? '/v1/explore/follow' : '/v1/explore/unfollow', body: {'ownerId': ownerId, 'folderId': folderId});
    await refreshShared();
  }

  // Blocking.
  Future<void> refreshBlocked() async {
    blocked = _people((await call('/v1/friends/blocked', get: true))['blocked']);
    notifyListeners();
  }

  Future<void> block(String userId) async {
    await call('/v1/friends/block', body: {'userId': userId});
    await Future.wait([refreshFriends(), refreshShared(), refreshConversations(), refreshBlocked()]);
  }

  Future<void> unblock(String userId) async {
    await call('/v1/friends/unblock', body: {'userId': userId});
    await refreshBlocked();
  }

  // Chat.
  void _upsert(Conversation c) {
    conversations = [c, ...conversations.where((x) => x.id != c.id)]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    notifyListeners();
  }

  /// Someone's photo, bio and public folders.
  Future<Profile> profile(String userId) async {
    final j = (await call('/v1/social/profile', body: {'userId': userId}))['profile'] as Map<String, dynamic>;
    return Profile(Person.fromJson(j), j);
  }

  // ---- signing in on a computer by scanning its code ----

  /// What is asking to sign in ("Chrome on Windows"). Throws if the code expired.
  Future<String> qrScan(String id) async =>
      (await call('/v1/auth/qr/scan', body: {'id': id}))['device'] as String? ?? 'A browser';
  Future<void> qrApprove(String id) => call('/v1/auth/qr/approve', body: {'id': id});
  Future<void> qrCancel(String id) => call('/v1/auth/qr/cancel', body: {'id': id});

  Future<Conversation> openDirect(String userId) async {
    final c = Conversation.fromJson(
      (await call('/v1/chat/direct', body: {'userId': userId}))['conversation'] as Map<String, dynamic>,
    );
    _upsert(c);
    return c;
  }

  Future<Conversation> createGroup(String title, List<String> memberIds) async {
    final c = Conversation.fromJson(
      (await call('/v1/chat/group', body: {'title': title, 'memberIds': memberIds}))['conversation']
          as Map<String, dynamic>,
    );
    _upsert(c);
    return c;
  }

  Future<(List<Message>, bool)> messages(String conversationId, {int? before, int? after}) async {
    final j = await call(
      '/v1/chat/messages',
      body: {'conversationId': conversationId, 'before': ?before, 'after': ?after},
    );
    return ([for (final m in (j['messages'] as List)) Message.fromJson(m as Map<String, dynamic>)], j['more'] == true);
  }

  // Typing bubbles: who is writing in each chat, and until when.
  final Map<String, Map<String, ({Person person, DateTime until})>> _typing = {};
  final Map<String, DateTime> _typingSentAt = {};
  Timer? _typingTimer;

  /// People writing in a chat right now (not you).
  List<Person> typingIn(String conversationId) {
    final now = DateTime.now();
    return [
      for (final t in (_typing[conversationId] ?? const {}).values)
        if (t.until.isAfter(now)) t.person,
    ];
  }

  /// Call as the user types; tells the others at most every 3 seconds.
  void sendTyping(String conversationId) {
    final now = DateTime.now();
    final last = _typingSentAt[conversationId];
    if (last != null && now.difference(last) < const Duration(seconds: 3)) return;
    _typingSentAt[conversationId] = now;
    unawaited(call('/v1/chat/typing', body: {'conversationId': conversationId}).then((_) {}, onError: (_) {}));
  }

  void _setTyping(String conversationId, String userId, Person? person) {
    final map = _typing.putIfAbsent(conversationId, () => {});
    if (person != null) {
      map[userId] = (person: person, until: DateTime.now().add(const Duration(seconds: 6)));
    } else if (map.remove(userId) == null) {
      return;
    }
    _sweepTyping();
    notifyListeners();
  }

  // Hides bubbles whose typing events stopped coming.
  void _sweepTyping() {
    _typingTimer?.cancel();
    DateTime? next;
    for (final map in _typing.values) {
      for (final t in map.values) {
        if (next == null || t.until.isBefore(next)) next = t.until;
      }
    }
    if (next == null) return;
    _typingTimer = Timer(next.difference(DateTime.now()) + const Duration(milliseconds: 20), () {
      final now = DateTime.now();
      for (final map in _typing.values) {
        map.removeWhere((_, t) => !t.until.isAfter(now));
      }
      _typing.removeWhere((_, map) => map.isEmpty);
      _sweepTyping();
      notifyListeners();
    });
  }

  Future<Message> send(
    String conversationId, {
    String? text,
    Map<String, Object?>? attachment,
    required String clientId,
    int? replyTo,
    List<String>? mentions,
  }) async {
    // The next keystroke announces typing again straight away.
    _typingSentAt.remove(conversationId);
    final j = await call(
      '/v1/chat/send',
      body: {
        'conversationId': conversationId,
        'text': ?text,
        'attachment': ?attachment,
        'clientId': clientId,
        'replyTo': ?replyTo,
        if (mentions != null && mentions.isNotEmpty) 'mentions': mentions,
      },
    );
    final m = Message.fromJson(j['message'] as Map<String, dynamic>);
    final c = conversations.where((x) => x.id == conversationId).firstOrNull;
    if (c != null) _upsert(c.copyWith(lastMessage: m, updatedAt: m.createdAt, unread: 0, lastReadId: m.id));
    return m;
  }

  Future<void> markRead(String conversationId, int messageId) async {
    final c = conversations.where((x) => x.id == conversationId).firstOrNull;
    if (c != null && c.unread == 0 && c.lastReadId >= messageId) return;
    if (c != null) {
      conversations = [
        for (final x in conversations)
          x.id == conversationId ? x.copyWith(unread: 0, lastReadId: max(x.lastReadId, messageId)) : x,
      ];
      notifyListeners();
    }
    try {
      await call('/v1/chat/read', body: {'conversationId': conversationId, 'messageId': messageId});
    } catch (_) {}
  }

  Future<void> deleteMessage(int id) => call('/v1/chat/delete', body: {'messageId': id});

  /// Adds, changes or removes (the same emoji again) your reaction.
  Future<Message> react(int messageId, String emoji) async {
    final j = await call('/v1/chat/react', body: {'messageId': messageId, 'emoji': emoji});
    return Message.fromJson(j['message'] as Map<String, dynamic>);
  }

  /// GIFs from GIPHY; `enabled` is false when the server has no GIPHY key.
  Future<({bool enabled, List<Gif> gifs})> gifs(String query) async {
    final j = await call('/v1/chat/gifs', body: {'query': query});
    return (
      enabled: j['enabled'] == true,
      gifs: [for (final g in (j['gifs'] as List? ?? const [])) Gif(Map<String, dynamic>.from(g as Map))],
    );
  }

  /// Sends a photo, video or GIF file for a chat, before the message.
  /// Returns its id; reports progress from 0 to 1.
  Future<String> upload(
    String conversationId, {
    required Stream<List<int>> data,
    required int length,
    void Function(double done)? onProgress,
  }) async {
    final token = auth.token;
    if (token == null) throw const SocialError('Please sign in again.');
    try {
      final j = await api.upload(
        '/v1/chat/upload?conversationId=${Uri.encodeQueryComponent(conversationId)}',
        data: data,
        length: length,
        token: token,
        onProgress: onProgress,
      );
      return (j['media'] as Map)['id'] as String;
    } on Unreachable {
      throw const SocialError('Can\'t reach the Swoopsy server. Check your connection and try again.');
    } on ApiError catch (e) {
      if (e.signedOut && auth.token == token) await auth.sessionExpired();
      throw SocialError(e.message);
    }
  }

  Future<Conversation?> manage(String action, Map<String, Object?> body) async {
    final j = await call('/v1/chat/$action', body: body);
    if (j['conversation'] is Map<String, dynamic>) {
      final c = Conversation.fromJson(j['conversation'] as Map<String, dynamic>);
      _upsert(c);
      return c;
    }
    await refreshConversations();
    return null;
  }

  // ---- live connection ----

  /// Keeps one live connection open while signed in and in the foreground.
  void connect() {
    if (_wanted || !auth.hasAccount) return;
    _wanted = true;
    unawaited(_run(++_generation));
  }

  void disconnect() {
    _wanted = false;
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
    final ended = _ended;
    if (ended != null && !ended.isCompleted) ended.complete();
    live = false;
  }

  /// Forgets everything (signed out or another account).
  void reset() {
    disconnect();
    friends = incoming = outgoing = const [];
    conversations = const [];
    shared = const [];
    sharedByMe = const {};
    _typing.clear();
    _typingSentAt.clear();
    _typingTimer?.cancel();
    publicMine = const {};
    blocked = const [];
    loaded = false;
    notifyListeners();
  }

  Future<void> _run(int generation) async {
    bool current() => _wanted && generation == _generation;
    while (current() && auth.hasAccount) {
      final token = auth.token;
      if (token == null) break;
      try {
        final res = await api.openStream('/v1/events', token: token);
        if (!current() || res.statusCode != 200) unawaited(res.stream.listen(null).cancel());
        if (!current()) break;
        if (res.statusCode == 401) {
          if (auth.token == token) await auth.sessionExpired();
          break;
        }
        // A server without live updates: the app still works, just without them.
        if (res.statusCode == 404) break;
        if (res.statusCode != 200) throw Exception('events ${res.statusCode}');
        final ended = Completer<void>();
        _ended = ended;
        var buf = '';
        void finish([Object? _]) {
          if (!ended.isCompleted) ended.complete();
        }

        _sub = res.stream
            .transform(utf8.decoder)
            .listen(
              (chunk) {
                buf += chunk;
                int i;
                while ((i = buf.indexOf('\n\n')) >= 0) {
                  final block = buf.substring(0, i);
                  buf = buf.substring(i + 2);
                  String? type;
                  var data = '{}';
                  for (final line in block.split('\n')) {
                    if (line.startsWith('event: ')) type = line.substring(7);
                    if (line.startsWith('data: ')) data = line.substring(6);
                  }
                  if (type == null) continue;
                  Map<String, dynamic> map;
                  try {
                    map = jsonDecode(data) as Map<String, dynamic>;
                  } catch (_) {
                    map = const {};
                  }
                  if (current()) _handle(type, map);
                }
              },
              onError: finish,
              onDone: finish,
              cancelOnError: true,
            );
        await ended.future;
      } catch (_) {
        // Dropped: wait and reconnect.
      } finally {
        _sub = null;
        _ended = null;
      }
      if (!current()) break;
      if (live) {
        live = false;
        notifyListeners();
      }
      await Future<void>.delayed(Duration(milliseconds: min(30000, 1000 * (1 << min(_retry++, 5)))));
    }
  }

  void _handle(String type, Map<String, dynamic> data) {
    switch (type) {
      case 'hello':
        _retry = 0;
        live = true;
        unawaited(refresh());
      case 'friends':
        unawaited(refreshFriends().catchError((_) {}));
      case 'typing':
        final person = Person.maybe(data['user']);
        if (person != null && person.id != me) _setTyping(data['conversationId'] as String, person.id, person);
      case 'message':
        final m = Message.fromJson(data['message'] as Map<String, dynamic>);
        // Their message arrived, so they stopped writing it.
        final senderId = m.sender?.id;
        if (senderId != null) _setTyping(m.conversationId, senderId, null);
        final c = conversations.where((x) => x.id == m.conversationId).firstOrNull;
        if (c != null && !m.deleted && (c.lastMessage == null || c.lastMessage!.id <= m.id)) {
          final mine = m.sender?.id == me;
          final isNew = c.lastMessage == null || c.lastMessage!.id < m.id;
          _upsert(
            c.copyWith(
              lastMessage: m,
              updatedAt: m.createdAt,
              unread: mine ? 0 : c.unread + (isNew ? 1 : 0),
              lastReadId: mine ? m.id : c.lastReadId,
            ),
          );
        } else {
          unawaited(refreshConversations().catchError((_) {}));
        }
      case 'receipt':
        final c = conversations.where((x) => x.id == data['conversationId']).firstOrNull;
        if (c != null) {
          _upsert(
            c.copyWith(
              readUpTo: (data['readUpTo'] as num?)?.toInt() ?? c.readUpTo,
              deliveredUpTo: (data['deliveredUpTo'] as num?)?.toInt() ?? c.deliveredUpTo,
            ),
          );
        }
      case 'conversation':
      case 'read':
        unawaited(refreshConversations().catchError((_) {}));
      case 'shared':
        unawaited(refreshShared().catchError((_) {}));
      case 'sync':
        onSync?.call();
    }
    _events.add(SocialEvent(type, data));
  }

  @override
  void dispose() {
    _typingTimer?.cancel();
    disconnect();
    _events.close();
    super.dispose();
  }
}

/// The code in a Swoopsy invite link (…/invite/CODE), if the text holds one.
String? inviteCodeIn(String? text) => RegExp(r'/invite/([A-Za-z0-9]{6,40})').firstMatch(text ?? '')?.group(1);

String inviteLinkFor(String code) => 'https://swoopsy.space/invite/$code';

/// Opens someone's profile on the website.
String profileLinkFor(String userId) => 'https://www.swoopsy.space/u/$userId';
