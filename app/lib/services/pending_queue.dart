import '../data/repo.dart';
import 'api.dart';
import 'suggester.dart';

/// Finishes work the share sheet could not do in its 1.5 seconds:
///
///  * posts saved offline (or before the preview loaded) get their metadata;
///  * every post gets an AI description and tags, and long captions are
///    mined for their practical content (ingredients, steps, a place);
///  * posts that were filed into a fallback folder are sorted by content,
///    into an existing folder or a new one the AI proposes.
///
/// Run on launch, on resume and when connectivity returns.
class PendingQueue {
  PendingQueue(this.repo, this.api, this.suggester);
  final Repo repo;
  final Api api;
  final Suggester suggester;
  bool _running = false;

  /// How many network requests run at once. The phone and the backend both
  /// handle a few in parallel well; one at a time made a backlog of saves
  /// (first launch, or a week of offline sharing) take minutes to fill in.
  static const concurrency = 4;

  /// Returns true when any post changed. [onProgress] runs after each step
  /// that changed something, so the screens fill in while later steps run.
  Future<bool> process({Future<void> Function()? onProgress}) async {
    if (_running) return false;
    _running = true;
    var changed = false;
    var metaChanged = false, aiChanged = false, extractChanged = false;
    Future<void> step(bool stepChanged) async {
      if (!stepChanged) return;
      changed = true;
      if (onProgress != null) await onProgress();
    }

    try {
      await _each(await repo.pendingMeta(), (post) async {
        final meta = await api.metadata(post.url);
        if (meta == null) {
          await repo.metaFailed(post.id);
        } else {
          await repo.applyMeta(post.id, meta);
          metaChanged = true;
        }
      });
      await step(metaChanged);

      // The AI calls run side by side; filing into folders runs one post at a
      // time so two posts cannot both create the same new folder.
      var filing = Future<void>.value();
      await _each(await repo.pendingAi(), (post) async {
        final answer = await suggester.ai(
          platform: post.platform,
          author: post.author,
          caption: post.caption,
          thumbnailUrl: post.thumbnailUrl,
        );
        await repo.setAi(post.id, answer.description, tags: answer.tags);
        if (answer.description != null || answer.tags.isNotEmpty) aiChanged = true;
        if (!post.needsSuggestion) return;

        final done = filing.then((_) async {
          // What the user taught us wins over the AI's opinion.
          final s =
              await suggester.local(
                platform: post.platform,
                author: post.author,
                caption: post.caption,
                excludePostId: post.id,
              ) ??
              answer.suggestion;
          final target = s == null
              ? null
              : s.folderId ?? (await repo.createFolder(s.newName!, emoji: s.newEmoji ?? '📁')).id;
          if (target != null && target != post.folderId) {
            await repo.movePosts([post.id], target);
            aiChanged = true;
          }
          await repo.clearNeedsSuggestion(post.id);
        });
        filing = done.catchError((_) {});
        await done;
      });
      await step(aiChanged);

      // Last and least urgent: mine long captions for the useful part.
      await _each(await repo.pendingExtract(), (post) async {
        final (points, place) = await api.extract(platform: post.platform, caption: post.caption!);
        await repo.setExtract(post.id, points, place);
        if (points.isNotEmpty || place != null) extractChanged = true;
      });
    } on Unreachable {
      // Still offline; try again next time.
    } finally {
      changed = changed || metaChanged || aiChanged || extractChanged;
      _running = false;
    }
    return changed;
  }

  /// Runs [work] for every item, [concurrency] at a time. The first error
  /// (such as [Unreachable]) stops new items from starting and is rethrown
  /// once the ones already running have finished.
  static Future<void> _each<T>(List<T> items, Future<void> Function(T) work) async {
    var next = 0;
    Object? error;
    StackTrace? trace;
    Future<void> worker() async {
      while (error == null && next < items.length) {
        final item = items[next++];
        try {
          await work(item);
        } catch (e, st) {
          error ??= e;
          trace ??= st;
        }
      }
    }

    await Future.wait([for (var i = 0; i < concurrency && i < items.length; i++) worker()]);
    if (error != null) Error.throwWithStackTrace(error!, trace!);
  }
}
