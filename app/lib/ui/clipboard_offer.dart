import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/store.dart';
import '../services/link_parser.dart';
import 'home_screen.dart';

const _offeredKey = 'clipboard_offered';

/// "Save the link you copied?" — a small card on the home screen when the
/// clipboard holds a link that is not saved yet.
///
/// Android only: iOS announces every clipboard read with a banner, and
/// browsers ask for permission, which would be more annoying than helpful.
/// Each link is offered once; "Not now" or saving it stops the offer.
class ClipboardOffer extends StatefulWidget {
  const ClipboardOffer({super.key, required this.store});
  final Store store;

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  State<ClipboardOffer> createState() => _ClipboardOfferState();
}

class _ClipboardOfferState extends State<ClipboardOffer> with WidgetsBindingObserver {
  String? _url;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (!ClipboardOffer.supported) return;
    String? text;
    try {
      if (!await Clipboard.hasStrings()) return;
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      return;
    }
    final url = extractUrl(text);
    final repo = widget.store.repo;
    if (url == null) return;
    if (url == await repo.kv(_offeredKey) || await repo.findByUrl([url]) != null) {
      _hide();
      return;
    }
    if (mounted) setState(() => _url = url);
  }

  void _hide() {
    if (mounted && _url != null) setState(() => _url = null);
  }

  Future<void> _dismiss(String url) async {
    await widget.store.repo.setKv(_offeredKey, url);
    _hide();
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      alignment: Alignment.topCenter,
      child: url == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Material(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.content_paste_rounded, size: 20, color: scheme.onPrimaryContainer),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Save the link you copied?',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(30, 2, 8, 0),
                        child: Text(
                          url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(onPressed: () => _dismiss(url), child: const Text('Not now')),
                          const SizedBox(width: 4),
                          FilledButton(
                            // The theme makes filled buttons full width.
                            style: FilledButton.styleFrom(minimumSize: const Size(88, 40)),
                            onPressed: () async {
                              await _dismiss(url);
                              if (context.mounted) await saveLinkText(context, widget.store, url);
                            },
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
