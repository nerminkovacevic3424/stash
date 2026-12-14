import 'dart:math';

import 'package:flutter/material.dart';

import '../data/store.dart';
import '../models.dart';
import 'post_card.dart';
import 'post_details.dart';
import 'widgets.dart';
import 'theme.dart';

final _rng = Random();

/// Picks one saved post you have not opened yet and shows it, with buttons to
/// watch it or get another. For when the library is big and you cannot choose.
Future<void> surpriseMe(BuildContext context, Store store) async {
  final pool = await store.repo.posts(watched: false);
  if (!context.mounted) return;
  if (pool.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('All caught up. You have opened everything you saved.')));
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _SurpriseSheet(store: store, pool: pool, parent: context),
  );
}

class _SurpriseSheet extends StatefulWidget {
  const _SurpriseSheet({required this.store, required this.pool, required this.parent});
  final Store store;
  final List<Post> pool;

  /// The screen underneath, which outlives this sheet.
  final BuildContext parent;

  @override
  State<_SurpriseSheet> createState() => _SurpriseSheetState();
}

class _SurpriseSheetState extends State<_SurpriseSheet> {
  late int _index = _rng.nextInt(widget.pool.length);

  void _another() {
    if (widget.pool.length < 2) return;
    var next = _index;
    while (next == _index) {
      next = _rng.nextInt(widget.pool.length);
    }
    setState(() => _index = next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final post = widget.pool[_index];
    final folder = widget.store.folderById(post.folderId);
    final summary = (post.aiDescription ?? post.caption)?.replaceAll(RegExp(r'\s+'), ' ').trim();

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('How about this one?', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              'Picked from ${widget.pool.length} ${widget.pool.length == 1 ? 'post' : 'posts'} you have not watched yet',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Row(
                key: ValueKey(post.id),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: SizedBox(
                      width: 110,
                      height: 140,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          PostImage(url: post.thumbnailUrl, platform: post.platform),
                          Positioned(left: 8, top: 8, child: PlatformBadge(post.platform, size: 22)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          postTitle(post),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        if (summary != null && summary.isNotEmpty)
                          Text(
                            summary,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        const SizedBox(height: 8),
                        Text(
                          [
                            'Saved ${_when(post.createdAt)}',
                            if (folder != null) '${folder.emoji} ${folder.name}',
                          ].join('  ·  '),
                          style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(style: fullWidthButton, 
              onPressed: () {
                Navigator.pop(context);
                openPost(widget.parent, widget.store, post);
              },
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Watch now'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: widget.pool.length < 2 ? null : _another,
                    icon: const Icon(Icons.casino_outlined),
                    label: const Text('Another one'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      showPostDetails(widget.parent, widget.store, post);
                    },
                    icon: const Icon(Icons.info_outline_rounded),
                    label: const Text('Details'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// "today", "3 days ago" or "3 Dec", to follow "Saved".
String _when(DateTime d) {
  final s = formatDate(d);
  return RegExp(r'^\d').hasMatch(s) && !s.endsWith('ago') ? s : s.toLowerCase();
}
