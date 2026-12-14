import 'package:flutter/material.dart';

import '../data/store.dart';
import '../models.dart';
import 'widgets.dart';

/// Posts whose pictures were already fetched again since the app started.
final _refreshed = <String>{};

/// Instagram and TikTok picture addresses stop working after a while. When
/// one fails to load, ask for fresh ones (once per post and app start).
void refreshPictures(Store store, Post post) {
  if (post.platform == Platform2.other || !_refreshed.add(post.id)) return;
  () async {
    try {
      final meta = await store.api.metadata(post.url);
      if (meta == null || !meta.ok || (meta.thumbnailUrl == null && meta.media.length < 2)) return;
      await store.mutate(() => store.repo.setPictures(post.id, meta.thumbnailUrl, meta.media));
    } catch (_) {
      // Offline or the post is gone: keep the placeholder.
    }
  }();
}

/// Swipeable photos of a carousel, photo post or Pinterest board, with a
/// counter and dots.
class PhotoGallery extends StatefulWidget {
  const PhotoGallery({super.key, required this.photos, this.platform, this.onBroken, this.onTap});
  final List<String> photos;
  final Platform2? platform;
  final VoidCallback? onBroken;
  final VoidCallback? onTap;

  @override
  State<PhotoGallery> createState() => _PhotoGalleryState();
}

class _PhotoGalleryState extends State<PhotoGallery> {
  final _pages = PageController();
  int _index = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.photos;
    return Semantics(
      label: 'Photo ${_index + 1} of ${photos.length}',
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _pages,
            itemCount: photos.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) => GestureDetector(
              onTap: widget.onTap,
              child: ColoredBox(
                color: Colors.black,
                child: PostImage(url: photos[i], platform: widget.platform, fit: BoxFit.contain, onError: widget.onBroken),
              ),
            ),
          ),
          Positioned(
            top: 10,
            right: 10,
            child: _Pill(text: '${_index + 1} / ${photos.length}'),
          ),
          if (photos.length <= 12)
            Positioned(
              left: 0,
              right: 0,
              bottom: 10,
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < photos.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        margin: const EdgeInsets.symmetric(horizontal: 2.5),
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: i == _index ? 1 : 0.5),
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

/// "▣ 5" on a card whose post has several photos.
class PhotoCount extends StatelessWidget {
  const PhotoCount(this.count, {super.key});
  final int count;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$count photos',
    child: _Pill(text: '$count', icon: Icons.photo_library_outlined),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(999)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 13, color: Colors.white), const SizedBox(width: 4)],
        Text(text, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    ),
  );
}
