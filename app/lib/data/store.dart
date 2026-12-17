import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../services/api.dart';
import '../services/auth.dart';
import '../services/calls.dart';
import '../services/pending_queue.dart';
import '../services/push.dart';
import '../services/social.dart';
import '../services/suggester.dart';
import '../services/sync.dart';
import 'repo.dart';
import 'samples.dart';

/// App-wide state for the main app. Screens listen to it and re-query on change.
class Store extends ChangeNotifier {
  Store(this.repo, {String? backendUrl, Api? api}) : api = api ?? Api(baseUrl: backendUrl) {
    suggester = Suggester(repo, this.api);
    queue = PendingQueue(repo, this.api, suggester);
    auth = Auth(repo, this.api);
    sync = SyncService(repo, this.api, auth);
    auth.beforeSignIn = sync.adopt;
    social = Social(this.api, auth);
    push = PushService(auth, social);
    calls = CallService(social);
    // A friend changed a folder of yours that you share with them.
    social.onSync = () => unawaited(background());
    _token = auth.token;
    auth.addListener(_onAuth);
  }

  late final Social social;
  late final PushService push;
  late final CallService calls;
  String? _token;

  /// Opens the live connection for the account restored at launch, or after
  /// the app comes back to the foreground.
  void startSocial() {
    _token = auth.token;
    if (!auth.hasAccount) return;
    social.connect();
    unawaited(social.refresh());
  }

  /// Signed out or into another account: drop the old social lists and
  /// connect again as the new account.
  void _onAuth() {
    if (auth.token == _token) return;
    _token = auth.token;
    social.reset();
    if (auth.hasAccount) {
      social.connect();
      unawaited(social.refresh());
    }
  }

  final Repo repo;
  final Api api;
  late final Suggester suggester;
  late final PendingQueue queue;
  late final SyncService sync;
  late final Auth auth;

  List<Folder> folders = const [];

  /// The newest saves across all folders, for the home screen.
  List<Post> recent = const [];

  /// Platforms with at least one saved post, most used first.
  List<Platform2> platforms = const [];
  int total = 0;
  int favorites = 0;
  int unwatched = 0;

  /// How many of the example posts (see samples.dart) are still here.
  int samples = 0;

  /// Most used AI tags with their post counts.
  List<MapEntry<String, int>> tags = const [];

  Folder? folderById(String id) {
    for (final f in folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  Future<void>? _reloading;
  bool _reloadAgain = false;

  /// Re-reads from disk. The share sheet writes from another process, so call
  /// this whenever the app comes back to the foreground.
  ///
  /// Calls that arrive while a reload is running are folded into one more
  /// pass after it, so a burst of changes (resume, background work, a tap)
  /// re-reads the library and rebuilds every screen once instead of each time.
  Future<void> reload() {
    if (_reloading != null) {
      _reloadAgain = true;
      return _reloading!;
    }
    return _reloading = _reloadLoop();
  }

  Future<void> _reloadLoop() async {
    try {
      do {
        _reloadAgain = false;
        await _read();
      } while (_reloadAgain);
    } finally {
      // Cleared before the loop's future completes, so a call made from here
      // on starts a fresh read instead of waiting on one that is finished.
      _reloading = null;
    }
    notifyListeners();
  }

  Future<void> _read() async {
    folders = await repo.folders();
    recent = await repo.posts(limit: 12);
    platforms = await repo.platforms();
    final (all, fav, todo) = await repo.counts();
    total = all;
    favorites = fav;
    unwatched = todo;
    tags = await repo.topTags();
    samples = (await samplePostIds(repo)).length;
  }

  /// Runs a write, refreshes the UI, then syncs in the background.
  Future<void> mutate(Future<void> Function() write) async {
    await write();
    await reload();
    unawaited(background());
  }

  /// Pending metadata/suggestions, then cloud sync. Safe to call often.
  Future<void> background() async {
    var changed = false;
    try {
      // Show each finished step (previews, then AI descriptions) as it lands
      // rather than only once the whole queue is done.
      changed = await queue.process(onProgress: reload);
      changed = await sync.sync() || changed;
    } catch (e) {
      debugPrint('background work failed: $e');
    }
    if (changed) await reload();
  }

  /// Signs out and removes the library from this device; it stays in the
  /// account. Returns false, doing nothing, when some saves have not reached
  /// the server yet and [force] is not set.
  Future<bool> signOut({bool force = false}) async {
    if (auth.hasAccount) {
      // This phone stops getting the account's notifications.
      await push.unregister();
      try {
        await sync.sync(); // waits for one already running…
        await sync.sync(); // …then sends anything saved meanwhile
      } catch (_) {}
      if (!force && await sync.unsynced() > 0) return false;
      await sync.clearLibrary();
    }
    await auth.signOut();
    await reload();
    return true;
  }

  /// Deletes the account on the server, then its library on this device.
  Future<void> deleteAccount(String password) async {
    await auth.deleteAccount(password);
    await sync.clearLibrary();
    await reload();
  }

  /// Moving a post by hand teaches the suggester, like an override in the share sheet.
  Future<void> movePost(Post post, String folderId) => mutate(() async {
    await repo.movePosts([post.id], folderId);
    await suggester.learnFromChoice(
      platform: post.platform,
      chosenFolderId: folderId,
      suggested: null,
      author: post.author,
      caption: post.caption,
    );
    await repo.setKv('last_folder', folderId);
  });
}
