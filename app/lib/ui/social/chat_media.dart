import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../../services/social.dart';
import '../dialogs.dart';

/// The quick reactions, and more to pick from.
const quickReactions = ['❤️', '😂', '😮', '😢', '🙏', '👍'];
const moreReactions = [
  '🔥', '😍', '🥰', '😘', '🤣', '😅', '😊', '😎', '🤩', '🥳', '😋', '🤤', //
  '🤔', '🙄', '😬', '😱', '😭', '😡', '🤯', '🥺', '😴', '🤗', '🫶', '👏', //
  '🙌', '💪', '👀', '💯', '✨', '🎉', '💔', '💀', '👎', '✅', '❌', '🍝', //
];

/// At most this many photos and videos in one message.
const maxMediaItems = 10;

/// Full address of a server path; full addresses pass through.
String mediaUrl(String path) => Person.photoUrl(path) ?? path;

String formatDuration(int seconds) {
  final m = seconds ~/ 60, s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// One photo, video or GIF as a picture: the file while it uploads,
/// then the one on the server.
class MediaThumb extends StatelessWidget {
  const MediaThumb({super.key, required this.item, this.fit = BoxFit.cover});
  final MediaItem item;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Container(
      color: const Color(0xFF1F1F24),
      alignment: Alignment.center,
      child: Icon(
        item.isVideo ? Icons.movie_outlined : Icons.image_outlined,
        color: scheme.onInverseSurface.withValues(alpha: 0.6),
      ),
    );
    final bytes = item.localBytes;
    if (bytes != null) return Image.memory(bytes, fit: fit, gaplessPlayback: true);
    final src = item.isVideo ? item.poster : item.url;
    if (src == null || src.isEmpty) return dark;
    return CachedNetworkImage(
      imageUrl: mediaUrl(src),
      fit: fit,
      fadeInDuration: const Duration(milliseconds: 120),
      placeholder: (_, _) => Container(color: scheme.surfaceContainerHighest),
      errorWidget: (_, _, _) => dark,
    );
  }
}

/// The photos and videos of a message: one large, or a grid of up to four
/// with "+N" on the last.
class MediaGrid extends StatelessWidget {
  const MediaGrid({super.key, required this.items, required this.onOpen, this.progress, this.maxWidth = 260});
  final List<MediaItem> items;
  final void Function(int index) onOpen;

  /// While uploading, 0 to 1.
  final double? progress;
  final double maxWidth;

  Widget _cell(BuildContext context, int i, {int more = 0}) {
    final item = items[i];
    return GestureDetector(
      onTap: progress == null ? () => onOpen(i) : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MediaThumb(item: item),
          if (item.isVideo)
            const Center(
              child: CircleAvatar(
                radius: 22,
                backgroundColor: Color(0x99000000),
                child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 30),
              ),
            ),
          if (item.isVideo && item.duration != null)
            Positioned(left: 6, bottom: 6, child: _Badge(formatDuration(item.duration!))),
          if (item.kind == 'gif') const Positioned(left: 6, bottom: 6, child: _Badge('GIF')),
          if (more > 0)
            Container(
              color: const Color(0x8C000000),
              alignment: Alignment.center,
              child: Text(
                '+$more',
                style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final n = items.length;
    Widget grid;
    if (n == 1) {
      grid = AspectRatio(aspectRatio: items.first.aspect, child: _cell(context, 0));
    } else {
      const gap = 2.0;
      Widget row(List<int> idx, double ratio) => AspectRatio(
        aspectRatio: ratio,
        child: Row(
          children: [
            for (final (k, i) in idx.indexed) ...[
              if (k > 0) const SizedBox(width: gap),
              Expanded(child: _cell(context, i, more: i == 3 && n > 4 ? n - 4 : 0)),
            ],
          ],
        ),
      );
      grid = n == 2
          ? row([0, 1], 2)
          : n == 3
          ? Column(children: [row([0], 2), const SizedBox(height: gap), row([1, 2], 2)])
          : Column(children: [row([0, 1], 2), const SizedBox(height: gap), row([2, 3], 2)]);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 360),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            grid,
            if (progress != null)
              Positioned.fill(
                child: Container(
                  color: const Color(0x59000000),
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      value: progress! <= 0 ? null : progress,
                      color: Colors.white,
                      strokeWidth: 3,
                      backgroundColor: const Color(0x40FFFFFF),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(6)),
    child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
  );
}

/// Opens the photos and videos full screen, starting at [index].
Future<void> openMediaViewer(BuildContext context, List<MediaItem> items, int index) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => MediaViewer(items: items, index: index)));

class MediaViewer extends StatefulWidget {
  const MediaViewer({super.key, required this.items, required this.index});
  final List<MediaItem> items;
  final int index;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final _pages = PageController(initialPage: widget.index);
  late int _at = widget.index;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.items.length;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: n > 1 ? Text('${_at + 1} of $n') : null,
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: n,
        onPageChanged: (i) => setState(() => _at = i),
        itemBuilder: (_, i) {
          final item = widget.items[i];
          if (item.isVideo) return _VideoPage(item: item, active: i == _at);
          return InteractiveViewer(
            maxScale: 4,
            child: Center(child: MediaThumb(item: item, fit: BoxFit.contain)),
          );
        },
      ),
    );
  }
}

/// Plays a chat video; pauses when swiped away.
class _VideoPage extends StatefulWidget {
  const _VideoPage({required this.item, required this.active});
  final MediaItem item;
  final bool active;

  @override
  State<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<_VideoPage> {
  VideoPlayerController? _video;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final file = widget.item.json['_file'] as String?;
    final c = file != null
        ? VideoPlayerController.file(File(file))
        : VideoPlayerController.networkUrl(Uri.parse(mediaUrl(widget.item.url)));
    _video = c;
    c.addListener(_changed);
    c.setLooping(true);
    c.initialize().then((_) {
      if (mounted && widget.active) c.play();
      if (mounted) setState(() {});
    }, onError: (_) {
      if (mounted) setState(() => _failed = true);
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_VideoPage old) {
    super.didUpdateWidget(old);
    final c = _video;
    if (c != null && c.value.isInitialized && old.active && !widget.active) c.pause();
  }

  @override
  void dispose() {
    _video?.removeListener(_changed);
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _video;
    if (_failed) {
      return const Center(
        child: Text('This video can\'t be played.', style: TextStyle(color: Colors.white70)),
      );
    }
    if (c == null || !c.value.isInitialized) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Center(child: MediaThumb(item: widget.item, fit: BoxFit.contain)),
          const Center(child: CircularProgressIndicator(color: Colors.white)),
        ],
      );
    }
    final v = c.value;
    return GestureDetector(
      onTap: () => v.isPlaying ? c.pause() : c.play(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(c))),
          if (!v.isPlaying)
            const Center(
              child: CircleAvatar(
                radius: 32,
                backgroundColor: Color(0x99000000),
                child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 44),
              ),
            ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 24,
            child: SafeArea(
              top: false,
              child: Row(
                children: [
                  Text(formatDuration(v.position.inSeconds), style: const TextStyle(color: Colors.white)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: VideoProgressIndicator(
                      c,
                      allowScrubbing: true,
                      colors: const VideoProgressColors(playedColor: Colors.white, bufferedColor: Colors.white38),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(formatDuration(v.duration.inSeconds), style: const TextStyle(color: Colors.white)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The reactions under a message. Tapping one adds or removes yours.
class ReactionChips extends StatelessWidget {
  const ReactionChips({super.key, required this.reactions, required this.me, required this.onTap, this.onLongPress});
  final List<Reaction> reactions;
  final String me;
  final void Function(String emoji) onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final r in reactions)
          Material(
            color: r.userIds.contains(me) ? scheme.primaryContainer : scheme.surfaceContainerHigh,
            shape: StadiumBorder(
              side: BorderSide(color: r.userIds.contains(me) ? scheme.primary : scheme.outlineVariant),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () => onTap(r.emoji),
              onLongPress: onLongPress,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Text(
                  r.userIds.length > 1 ? '${r.emoji} ${r.userIds.length}' : r.emoji,
                  style: TextStyle(fontSize: 14, color: scheme.onSurface),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// What the message sheet returns: an emoji to react with, or an action.
sealed class MessageChoice {
  const MessageChoice();
}

class ReactWith extends MessageChoice {
  const ReactWith(this.emoji);
  final String emoji;
}

class MessageAction extends MessageChoice {
  const MessageAction(this.name);
  final String name;
}

/// Long-press sheet: the quick reactions, more emoji, and the actions.
Future<MessageChoice?> messageSheet(
  BuildContext context, {
  required bool canReact,
  String? current,
  List<Option<String>> actions = const [],
}) => showModalBottomSheet<MessageChoice>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => _MessageSheet(canReact: canReact, current: current, actions: actions),
);

class _MessageSheet extends StatefulWidget {
  const _MessageSheet({required this.canReact, required this.current, required this.actions});
  final bool canReact;
  final String? current;
  final List<Option<String>> actions;

  @override
  State<_MessageSheet> createState() => _MessageSheetState();
}

class _MessageSheetState extends State<_MessageSheet> {
  bool _more = false;

  Widget _emoji(BuildContext context, String e, {double size = 28}) {
    final scheme = Theme.of(context).colorScheme;
    final mine = widget.current == e;
    return Tooltip(
      message: 'React $e',
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => Navigator.pop(context, ReactWith(e)),
        child: Container(
          width: size + 18,
          height: size + 18,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: mine ? scheme.primaryContainer : null,
          ),
          child: Text(e, style: TextStyle(fontSize: size)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.canReact)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final e in quickReactions) _emoji(context, e),
                  IconButton.filledTonal(
                    tooltip: 'More emoji',
                    onPressed: () => setState(() => _more = !_more),
                    icon: Icon(_more ? Icons.expand_less_rounded : Icons.add_rounded),
                  ),
                ],
              ),
            ),
          if (widget.canReact && _more)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                alignment: WrapAlignment.center,
                children: [for (final e in moreReactions) _emoji(context, e, size: 24)],
              ),
            ),
          if (widget.canReact && widget.actions.isNotEmpty) Divider(color: scheme.outlineVariant),
          for (final a in widget.actions)
            ListTile(
              leading: Icon(a.icon, color: a.destructive ? scheme.error : null),
              title: Text(a.label, style: TextStyle(color: a.destructive ? scheme.error : null)),
              onTap: () => Navigator.pop(context, MessageAction(a.value)),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// What the GIF sheet returns: a GIF from search, or a request to pick a file.
sealed class GifChoice {
  const GifChoice();
}

class PickedGif extends GifChoice {
  const PickedGif(this.gif);
  final Gif gif;
}

class GifFromFile extends GifChoice {
  const GifFromFile();
}

Future<GifChoice?> gifSheet(BuildContext context, Social social) => showModalBottomSheet<GifChoice>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => GifSheet(search: social.gifs),
);

class GifSheet extends StatefulWidget {
  const GifSheet({super.key, required this.search});
  final Future<({bool enabled, List<Gif> gifs})> Function(String query) search;

  @override
  State<GifSheet> createState() => _GifSheetState();
}

class _GifSheetState extends State<GifSheet> {
  final _query = TextEditingController();
  Timer? _debounce;
  bool _loading = true;
  bool _enabled = true;
  String? _error;
  List<Gif> _gifs = const [];
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_run(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _run(String q) async {
    final n = ++_asked;
    setState(() => _loading = true);
    try {
      final r = await widget.search(q.trim());
      if (!mounted || n != _asked) return;
      setState(() {
        _enabled = r.enabled;
        _gifs = r.gifs;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || n != _asked) return;
      setState(() {
        _error = e is SocialError ? e.message : 'GIFs could not load. Try again.';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final height = MediaQuery.sizeOf(context).height * 0.75;
    return SizedBox(
      height: height,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          children: [
            const SheetHeader(title: 'Send a GIF'),
            if (_enabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: _query,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search GIPHY',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: scheme.surfaceContainerHigh,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                  ),
                  onChanged: (v) {
                    _debounce?.cancel();
                    _debounce = Timer(const Duration(milliseconds: 350), () => _run(v));
                  },
                  onSubmitted: _run,
                ),
              ),
            Expanded(
              child: !_enabled
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            'GIF search is not switched on for this server yet. You can still send a GIF from your phone.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: () => Navigator.pop(context, const GifFromFile()),
                            icon: const Icon(Icons.gif_box_outlined),
                            label: const Text('Choose a GIF file'),
                          ),
                        ],
                      ),
                    )
                  : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!, textAlign: TextAlign.center),
                          TextButton(onPressed: () => _run(_query.text), child: const Text('Try again')),
                        ],
                      ),
                    )
                  : _loading && _gifs.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : _gifs.isEmpty
                  ? Center(child: Text('No GIFs found', style: TextStyle(color: scheme.onSurfaceVariant)))
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        mainAxisSpacing: 4,
                        crossAxisSpacing: 4,
                      ),
                      itemCount: _gifs.length,
                      itemBuilder: (_, i) {
                        final g = _gifs[i];
                        return Semantics(
                          button: true,
                          label: g.title.isEmpty ? 'GIF' : g.title,
                          child: GestureDetector(
                            onTap: () => Navigator.pop(context, PickedGif(g)),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: CachedNetworkImage(
                                imageUrl: g.url,
                                fit: BoxFit.cover,
                                placeholder: (_, _) => Container(color: scheme.surfaceContainerHighest),
                                errorWidget: (_, _, _) => Container(color: scheme.surfaceContainerHighest),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (_enabled)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('Powered by GIPHY', style: Theme.of(context).textTheme.labelSmall),
              ),
          ],
        ),
      ),
    );
  }
}

/// A picked photo or video, before it is sent.
class StagedMedia {
  StagedMedia({
    required this.kind,
    required this.length,
    required this.open,
    this.bytes,
    this.path,
    this.width,
    this.height,
    this.duration,
  });

  /// 'image', 'gif' or 'video'.
  final String kind;
  final int length;

  /// Reads the file from the start (again on a retry).
  final Stream<List<int>> Function() open;

  /// Pictures only: shown in the tray and the message while uploading.
  final Uint8List? bytes;

  /// Videos: the file, to play before the upload is done.
  final String? path;
  final int? width;
  final int? height;
  final int? duration;

  bool get isVideo => kind == 'video';

  /// How the message shows it until the server has it.
  MediaItem get local => MediaItem({
    'kind': kind,
    'url': '',
    '_file': ?path,
    'width': ?width,
    'height': ?height,
    'duration': ?duration,
    '_bytes': ?bytes,
  });
}

/// The picked photos and videos above the message box.
class StagedTray extends StatelessWidget {
  const StagedTray({super.key, required this.items, required this.onRemove});
  final List<StagedMedia> items;
  final void Function(int index) onRemove;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 84,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, i) {
        final s = items[i];
        return SizedBox(
          width: 72,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: ClipRRect(borderRadius: BorderRadius.circular(12), child: MediaThumb(item: s.local)),
              ),
              if (s.isVideo)
                Positioned(
                  left: 4,
                  bottom: 4,
                  child: _Badge(s.duration != null ? '▶ ${formatDuration(s.duration!)}' : '▶'),
                ),
              if (s.kind == 'gif') const Positioned(left: 4, bottom: 4, child: _Badge('GIF')),
              Positioned(
                right: -6,
                top: -6,
                child: Material(
                  color: Colors.black87,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => onRemove(i),
                    child: const Padding(
                      padding: EdgeInsets.all(3),
                      child: Icon(Icons.close_rounded, size: 16, color: Colors.white, semanticLabel: 'Remove'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// "📷 Photo", "🎥 Video", "GIF", "📷 3 photos", then the caption.
String mediaSummary(List<MediaItem> items, String caption) {
  final videos = items.where((i) => i.isVideo).length;
  final gifs = items.where((i) => i.kind == 'gif').length;
  final photos = items.length - videos - gifs;
  final String what;
  if (items.length == 1) {
    what = videos == 1 ? '🎥 Video' : (gifs == 1 ? 'GIF' : '📷 Photo');
  } else if (videos == items.length) {
    what = '🎥 ${items.length} videos';
  } else if (photos == items.length) {
    what = '📷 ${items.length} photos';
  } else if (gifs == items.length) {
    what = '${items.length} GIFs';
  } else {
    what = '📎 ${items.length} photos and videos';
  }
  return caption.trim().isEmpty ? what : '$what: ${caption.trim()}';
}

/// What the answered message is, in a few words.
String quoteText(ReplyTo q) {
  if (q.deleted) return 'Message deleted';
  final media = q.attachment?.media ?? const <MediaItem>[];
  if (media.isNotEmpty) return mediaSummary(media, q.text);
  if (q.kind == 'post') return 'A post';
  if (q.kind == 'folder') return 'A folder';
  return q.text.isEmpty ? 'Message' : q.text;
}

String _quoteWho(ReplyTo q, String me) => q.sender?.id == me ? 'You' : (q.sender?.displayName ?? 'Someone');

/// The first picture of the answered message, small.
Widget? _quoteThumb(ReplyTo q) {
  if (q.deleted) return null;
  final media = q.attachment?.media ?? const <MediaItem>[];
  if (media.isEmpty) return null;
  return ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: SizedBox(width: 36, height: 36, child: MediaThumb(item: media.first)),
  );
}

/// The answered message, shown above a reply. Tap to go to it.
class QuoteBox extends StatelessWidget {
  const QuoteBox({super.key, required this.quote, required this.me, this.onTap});
  final ReplyTo quote;
  final String me;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final thumb = _quoteThumb(quote);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 160),
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.primary, width: 3))),
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _quoteWho(quote, me),
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: scheme.primary),
                      ),
                      Text(
                        quoteText(quote),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: quote.deleted ? scheme.outline : scheme.onSurfaceVariant,
                          fontStyle: quote.deleted ? FontStyle.italic : null,
                        ),
                      ),
                    ],
                  ),
                ),
                if (thumb != null) ...[const SizedBox(width: 8), thumb],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Replying to Ana" over the message box, with a button to cancel.
class ReplyBar extends StatelessWidget {
  const ReplyBar({super.key, required this.quote, required this.me, required this.onClose});
  final ReplyTo quote;
  final String me;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final thumb = _quoteThumb(quote);
    final who = quote.sender?.id == me ? 'yourself' : (quote.sender?.displayName ?? 'someone');
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.primary, width: 3))),
      child: Row(
        children: [
          Icon(Icons.reply_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Replying to $who',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: scheme.primary),
                ),
                Text(
                  quoteText(quote),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (thumb != null) ...[const SizedBox(width: 8), thumb],
          IconButton(tooltip: 'Cancel reply', icon: const Icon(Icons.close_rounded, size: 20), onPressed: onClose),
        ],
      ),
    );
  }
}

/// Drag a message to the right to answer it, like other chat apps.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.enabled, required this.onReply, required this.child});
  final bool enabled;
  final VoidCallback onReply;
  final Widget child;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> with SingleTickerProviderStateMixin {
  static const _trigger = 64.0;
  late final _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 180));
  double _dx = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _back.addListener(() => setState(() => _dx = _dx * (1 - _back.value)));
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _back.stop(),
      onHorizontalDragUpdate: (d) {
        final next = (_dx + d.delta.dx).clamp(0.0, _trigger * 1.4);
        final armed = next >= _trigger;
        if (armed && !_armed) HapticFeedback.selectionClick();
        setState(() {
          _dx = next;
          _armed = armed;
        });
      },
      onHorizontalDragEnd: (_) {
        if (_armed) widget.onReply();
        _armed = false;
        _back.forward(from: 0);
      },
      onHorizontalDragCancel: () {
        _armed = false;
        _back.forward(from: 0);
      },
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 4)
            Positioned(
              left: 4,
              child: Opacity(
                opacity: (_dx / _trigger).clamp(0.0, 1.0),
                child: CircleAvatar(
                  radius: 15,
                  backgroundColor: _armed ? scheme.primary : scheme.surfaceContainerHigh,
                  child: Icon(Icons.reply_rounded, size: 18, color: _armed ? scheme.onPrimary : scheme.onSurfaceVariant),
                ),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}
