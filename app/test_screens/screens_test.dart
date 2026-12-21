// Renders the main screens to PNGs for design review (not a regression test):
//
//   flutter test test_screens --update-goldens
//
// Output lands in test_screens/shots/. Uses seeded data and painted stand-in
// images, so no device, backend or network is needed.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stash/data/repo.dart';
import 'package:stash/data/samples.dart';
import 'package:stash/data/store.dart';
import 'package:stash/models.dart';
import 'package:stash/services/api.dart';
import 'package:stash/services/reminders.dart';
import 'package:stash/share/share_sheet.dart';
import 'package:stash/ui/account_screen.dart';
import 'package:stash/ui/backup_screen.dart';
import 'package:stash/ui/auth_screens.dart';
import 'package:stash/ui/dialogs.dart';
import 'package:stash/ui/folder_screen.dart';
import 'package:stash/ui/folder_sheets.dart';
import 'package:stash/ui/home_screen.dart';
import 'package:stash/ui/onboarding_screen.dart';
import 'package:stash/ui/tidy_screen.dart';
import 'package:stash/ui/search_screen.dart';
import 'package:stash/ui/theme.dart';
import 'package:stash/ui/widgets.dart';
import 'package:stash/ui/wide_shell.dart';
import 'package:stash/ui/post_card.dart';
import 'package:stash/services/calls.dart' show CallPeerView, CallPhase;
import 'package:stash/services/social.dart' show Attachment, Gif, LinkPreview, MediaItem, Message, Person, Reaction, Receipt, ReplyTo;
import 'package:stash/ui/social/call_screen.dart' show CallOverlay;
import 'package:stash/ui/social/chats_screen.dart' show CallLogRow, LinkPreviewCard, LinkText, Ticks;
import 'package:stash/ui/social/chat_media.dart';
import 'package:stash/ui/social/common.dart' show showProfile;
import 'package:stash/ui/social/profile_screen.dart' show ProfileScreen;
import 'package:stash/ui/main_shell.dart' show MainShell;

class _Painted extends ImageProvider<_Painted> {
  const _Painted(this.image);
  final ui.Image image;

  @override
  Future<_Painted> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Painted key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image.clone())));
}

final _images = <ui.Image>[];

Future<void> _paintImages() async {
  const palettes = [
    [Color(0xFFFFB199), Color(0xFFFF0844)],
    [Color(0xFF43E97B), Color(0xFF38F9D7)],
    [Color(0xFF4FACFE), Color(0xFF00F2FE)],
    [Color(0xFFFA709A), Color(0xFFFEE140)],
    [Color(0xFF30CFD0), Color(0xFF330867)],
    [Color(0xFFA18CD1), Color(0xFFFBC2EB)],
    [Color(0xFFF6D365), Color(0xFFFDA085)],
    [Color(0xFF5EE7DF), Color(0xFFB490CA)],
  ];
  for (final p in palettes) {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    const size = Size(200, 250);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = ui.Gradient.linear(Offset.zero, size.bottomRight(Offset.zero), p),
    );
    canvas.drawCircle(const Offset(140, 80), 60, Paint()..color = const Color(0x33FFFFFF));
    canvas.drawCircle(const Offset(50, 200), 80, Paint()..color = const Color(0x22000000));
    _images.add(await rec.endRecording().toImage(200, 250));
  }
}

class _FakeApi extends Api {
  _FakeApi(this.folderId);
  final String folderId;

  /// Account calls: signing up works (for the Settings picture); the rest is "offline".
  @override
  Future<Map<String, dynamic>> call(
    String path, {
    Map<String, Object?>? body,
    String? token,
    bool get = false,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (path == '/v1/auth/register') {
      return {
        'token': 'test-token',
        'user': {
          'id': '00000000-0000-4000-8000-000000000001',
          'email': body?['email'],
          'name': body?['name'],
          'emailVerified': true,
          'username': 'nermin',
          'bio': 'Recipes, travel and workouts I keep meaning to try.',
          'avatar': null,
        },
      };
    }
    if (path == '/v1/social/profile' && body?['userId'] == '00000000-0000-4000-8000-000000000001') {
      return {
        'profile': {
          'id': '00000000-0000-4000-8000-000000000001',
          'name': 'Nermin',
          'username': 'nermin',
          'avatar': null,
          'bio': 'Recipes, travel and workouts I keep meaning to try.',
          'state': 'self',
          'friends': 8,
          'joinedAt': '2025-03-14T10:00:00Z',
          'publicFolders': [
            {'id': 'p1', 'name': 'Recipes', 'emoji': '🍳', 'color': 1, 'count': 4, 'followers': 3, 'covers': ['https://img/1', 'https://img/2', 'https://img/3']},
          ],
        },
      };
    }
    if (path == '/v1/social/profile') {
      return {
        'profile': {
          'id': '00000000-0000-4000-8000-000000000002',
          'name': 'Ana Lee',
          'username': 'ana',
          'avatar': null,
          'bio': 'Weeknight dinners, city breaks and the odd 10k. Send me your best pasta.',
          'state': body?['userId'] == '00000000-0000-4000-8000-000000000003' ? 'none' : 'friends',
          'friends': 12,
          'joinedAt': '2024-11-02T10:00:00Z',
          'publicFolders': [
            {'id': 'f1', 'name': 'Pasta night', 'emoji': '🍝', 'color': 2, 'count': 14, 'followers': 5, 'following': true, 'covers': ['https://img/4', 'https://img/5', 'https://img/6']},
            {'id': 'f2', 'name': 'Weekend trips along the Adriatic coast with the whole family', 'emoji': '🚗', 'color': 5, 'count': 31, 'followers': 0, 'covers': []},
            {'id': 'f3', 'name': 'Running', 'emoji': '🏃', 'color': 3, 'count': 6, 'followers': 1, 'covers': ['https://img/7']},
          ],
        },
      };
    }
    throw Unreachable();
  }

  @override
  Future<bool> ping() async => true;

  @override
  Future<List<String>?> search(String query, List<Map<String, String>> posts) async => [
    for (final p in posts)
      if (p['text']!.contains('pasta') || p['text']!.contains('chicken')) p['id']!,
  ];

  @override
  Future<Map<String, dynamic>?> tidy(Map<String, Object?> library) async {
    final folders = library['folders']! as List;
    String id(String name) => (folders.firstWhere((f) => (f as Map)['name'] == name) as Map)['id'] as String;
    final unsorted = (library['unsorted']! as List).cast<Map>();
    return {
      'merges': [
        {'fromId': id('Gift ideas'), 'intoId': id('Home ideas'), 'reason': 'Both collect things to buy for the home.'},
      ],
      'renames': [
        {'folderId': id('Funny'), 'name': 'Pets', 'emoji': '🐾', 'reason': 'Everything inside is about cats.'},
      ],
      'moves': [
        for (final p in unsorted)
          if (!'${p['text']}'.contains('equipment')) {'postId': p['id'], 'folderId': id('Recipes')},
      ],
      'groups': [
        {
          'name': 'Home Workouts',
          'emoji': '🧘',
          'postIds': [
            for (final p in unsorted)
              if ('${p['text']}'.contains('equipment')) p['id'],
          ],
          'reason': 'Two no-equipment routines you can do at home.',
        },
      ],
    };
  }

  @override
  Future<PostMeta?> metadata(String url, {Duration timeout = const Duration(seconds: 8)}) async => PostMeta(
    url: url,
    resolved: true,
    author: 'pasta.grannies',
    caption: 'Creamy garlic butter pasta in 15 minutes. Save this for a lazy weeknight #pasta #dinner',
    thumbnailUrl: 'img3',
    ok: true,
  );

  @override
  Future<AiAnswer> suggest({
    required Platform2 platform,
    required String? author,
    required String? caption,
    required String? thumbnailUrl,
    required List<String> hashtags,
    required List<Folder> folders,
    required Map<String, FolderContext> context,
    required List<Map<String, String>> hints,
    Duration timeout = const Duration(seconds: 8),
  }) async => AiAnswer(
    suggestion: FolderSuggestion.existing(folderId, SuggestionSource.ai),
    description: 'A 15-minute creamy garlic butter pasta recipe',
  );
}

Future<void> _loadFonts() async {
  // The Flutter SDK's fonts sit next to the test runner
  // (bin/cache/artifacts/engine/<platform>/flutter_tester). File names are
  // capitalised on Linux and macOS.
  final dir = '${File(Platform.resolvedExecutable).parent.parent.parent.path}/material_fonts';
  Future<ByteData> bytes(String name) async {
    final file = Directory(dir)
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.uri.pathSegments.last.toLowerCase() == name);
    return ByteData.view((await file.readAsBytes()).buffer);
  }

  final roboto = FontLoader('Roboto');
  for (final w in ['regular', 'medium', 'bold', 'black']) {
    roboto.addFont(bytes('roboto-$w.ttf'));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(bytes('materialicons-regular.otf'))).load();
  for (final path in ['C:/Windows/Fonts/seguiemj.ttf', '/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf']) {
    final emoji = File(path);
    if (!emoji.existsSync()) continue;
    await (FontLoader('Emoji')..addFont(Future.value(ByteData.view(emoji.readAsBytesSync().buffer)))).load();
    break;
  }
}

const _posts = [
  (
    'Recipes',
    'instagram',
    'pasta.grannies',
    'Creamy garlic butter pasta in 15 minutes #pasta #dinner',
    'Try with lemon',
  ),
  ('Recipes', 'tiktok', 'bakewithmia', 'The only banana bread recipe you will ever need', null),
  ('Recipes', 'instagram', 'weeknight.kitchen', 'Sheet pan chicken with crispy potatoes', null),
  ('Recipes', 'tiktok', 'ramenlab', 'Spicy miso ramen from scratch, step by step', null),
  ('Travel', 'instagram', 'slowtravel', 'Hidden beaches in southern Albania you need to see', null),
  ('Travel', 'tiktok', 'lisbon.local', '48 hours in Lisbon: where to eat, what to skip', null),
  ('Travel', 'instagram', 'trainlines', 'The most scenic rail route in Switzerland', null),
  ('Workouts', 'tiktok', 'coach.dani', '10 minute core routine, no equipment', null),
  ('Workouts', 'instagram', 'mobilityfix', 'Fix tight hips with these three stretches', null),
  ('Home ideas', 'instagram', 'smallspaces', 'Renter friendly kitchen makeover under 200', null),
  ('Funny', 'tiktok', 'catdistributor', 'He does this every single morning', null),
  ('Workouts', 'youtube', 'movewithnicole', '20 minute full body pilates, no equipment', null),
  ('Home ideas', 'facebook', 'diy.home', 'Small balcony makeover on a budget', null),
  ('Travel', 'other', null, 'A slow weekend in the Scottish Highlands', null),
];

const _tags = [
  ['pasta', 'quick dinner'],
  ['chicken', 'one pan'],
  ['beaches', 'albania'],
  ['trains', 'switzerland'],
  ['stretching', 'hips'],
  ['cats'],
];

const _descriptions = [
  'A 15-minute creamy garlic butter pasta recipe',
  'One-pan chicken thighs with crispy potatoes, lemon and garlic for busy weeknights',
  'Quiet beaches on the southern Albanian coast',
  'The most scenic train ride through the Swiss Alps',
  'Three stretches that loosen tight hips',
  'A cat with a very strict morning routine',
];

Future<Repo> _seed() async {
  final repo = await Repo.open(path: inMemoryDatabasePath, factory: databaseFactoryFfiNoIsolate);
  final ids = <String, String>{};
  for (final (name, emoji, color) in [
    ('Recipes', '🍳', 2),
    ('Travel', '✈️', 6),
    ('Workouts', '🏋️', 4),
    ('Home ideas', '🛋️', 3),
    ('Funny', '😂', 7),
    ('Gift ideas', '🎁', 1),
  ]) {
    ids[name] = (await repo.createFolder(name, emoji: emoji, color: color)).id;
  }
  var i = 0;
  for (final (folder, platform, author, caption, note) in _posts) {
    final url = switch (platform) {
      'tiktok' => 'https://www.tiktok.com/@$author/video/10$i',
      'youtube' => 'https://www.youtube.com/watch?v=SEEDvideo0$i',
      'facebook' => 'https://www.facebook.com/reel/90$i',
      'other' => 'https://vimeo.com/7697987$i',
      _ => 'https://www.instagram.com/reel/SEED$i/',
    };
    await repo.insertPost(
      link: LinkInfo(platform: Platform2.parse(platform), url: url, author: author),
      sourceUrl: url,
      folderId: ids[folder]!,
      meta: PostMeta(url: url, resolved: true, author: author, caption: caption, thumbnailUrl: 'img$i', ok: true),
      note: note,
      aiDescription: i.isEven ? _descriptions[i ~/ 2 % _descriptions.length] : null,
      aiDone: true,
      tags: i.isEven ? _tags[i ~/ 2 % _tags.length] : const [],
    );
    // Spread the save dates so "Today / Yesterday / 12 Mar" all show up.
    await repo.db.rawUpdate('UPDATE posts SET created_at = created_at - ? WHERE url = ?', [
      (_posts.length - i - 1) * 30 * 3600 * 1000,
      url,
    ]);
    i++;
  }
  // Give the first recipe the full treatment: key points, a place, watched, favorite, a reminder.
  final first = (await repo.posts()).firstWhere((p) => p.author == 'pasta.grannies');
  await repo.setExtract(first.id, const [
    '200 g spaghetti, 4 cloves garlic, 50 g butter',
    '150 ml cream, parmesan, black pepper',
    'Fry the garlic in butter for one minute',
    'Add cream and pasta water, toss with the pasta',
  ], 'Trattoria Zà Zà, Florence');
  await repo.setFavorites([first.id], true);
  await repo.setReminder(first.id, DateTime.now().add(const Duration(days: 1)));
  final watched = await repo.posts(limit: 5);
  await repo.setWatched([for (final p in watched) p.id], true);
  return repo;
}

/// A store whose AI calls are answered by the fake.
Store _withApi(Store store, Repo repo) => Store(repo, api: _FakeApi(''))..folders = store.folders;

void main() {
  sqfliteFfiInit();

  setUpAll(() async {
    await _loadFonts();
    await _paintImages();
    postImageProvider = (url) =>
        _Painted(_images[(int.tryParse(url.replaceAll(RegExp(r'\D'), '')) ?? 0) % _images.length]);
  });

  Future<void> shot(
    WidgetTester tester,
    String name,
    Future<Widget> Function(Repo repo, Store store) build, {
    Brightness brightness = Brightness.light,
    Future<void> Function()? after,
    Size size = const Size(390, 844),
    bool wide = false,
  }) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 94, bottom: 68);
    addTearDown(tester.view.reset);

    late Repo repo;
    late Store store;
    late Widget child;
    await tester.runAsync(() async {
      repo = await _seed();
      store = Store(repo);
      await store.reload();
      child = await build(repo, store);
    });

    debugDisableShadows = false;
    final theme = buildTheme(brightness, fontFamily: 'Roboto', fontFamilyFallback: const ['Emoji']);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        navigatorKey: navigator,
        builder: wide ? (_, page) => WideShell(store: store, navigator: navigator, child: page!) : null,
        home: child,
      ),
    );
    // Let real database futures and timers settle, then draw.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 300));
    }
    if (after != null) {
      await after();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/$name.png'));
    debugDisableShadows = true;
    await tester.runAsync(() => repo.db.close());
  }

  Widget overPost(Widget sheet) => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF2B2B3A), Color(0xFF8A5A44), Color(0xFF1A1A1F)],
          ),
        ),
      ),
      sheet,
    ],
  );

  Future<Widget> shareSheet(Repo repo, {String? link}) async {
    final recipes = (await repo.folders()).firstWhere((f) => f.name == 'Recipes');
    return overPost(
      ShareSheet(
        repo: repo,
        api: _FakeApi(recipes.id),
        sharedText: link ?? 'https://www.instagram.com/reel/NEWPOST1/',
        onClose: () {},
      ),
    );
  }

  testWidgets('home', (t) => shot(t, 'home_light', (_, store) async => HomeScreen(store: store)));

  testWidgets(
    'home menu',
    (t) => shot(
      t,
      'home_menu',
      (_, store) async => HomeScreen(store: store),
      brightness: Brightness.dark,
      after: () async {
        await t.tap(find.byTooltip('Menu'));
      },
    ),
  );

  testWidgets(
    'home wide',
    (t) => shot(t, 'home_wide', (_, store) async => HomeScreen(store: store), size: const Size(1280, 800), wide: true),
  );

  testWidgets('folder wide', (t) async {
    await shot(
      t,
      'folder_wide',
      (_, store) async => HomeScreen(store: store),
      size: const Size(1280, 800),
      wide: true,
      after: () => t.tap(find.text('Recipes').first),
    );
  });

  testWidgets('folder as list', (t) async {
    await shot(t, 'folder_list', (repo, store) async {
      await repo.setKv('post_view', 'list');
      await repo.setKv('post_sort', 'toWatch');
      final f = store.folders.firstWhere((f) => f.name == 'Travel');
      return FolderScreen(store: store, folderId: f.id);
    });
  });

  testWidgets('folder sort menu', (t) async {
    await shot(t, 'folder_sort', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () => t.tap(find.byTooltip('Sort')));
  });

  testWidgets('surprise me', (t) async {
    await shot(
      t,
      'surprise',
      (_, store) async => HomeScreen(store: store),
      after: () => t.tap(find.text('Pick something to watch for me')),
    );
  });

  testWidgets('undo', (t) async {
    await shot(
      t,
      'undo',
      (repo, store) async {
        final f = store.folders.firstWhere((f) => f.name == 'Recipes');
        return FolderScreen(store: store, folderId: f.id);
      },
      after: () async {
        await t.longPress(find.byType(PostTile).first);
        await t.pump(const Duration(milliseconds: 300));
        await t.tap(find.byTooltip('Delete'));
      },
    );
  });

  testWidgets('copied link offer', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return switch (call.method) {
        'Clipboard.hasStrings' => {'value': true},
        'Clipboard.getData' => {'text': 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'},
        _ => null,
      };
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await shot(t, 'clipboard_offer', (_, store) async => HomeScreen(store: store));
  });

  testWidgets('home with examples', (t) async {
    await shot(t, 'home_examples', (repo, store) async {
      await repo.db.delete('posts');
      await repo.db.delete('folders', where: "id != 'unsorted'");
      await addSamples(repo);
      await store.reload();
      return HomeScreen(store: store);
    });
  });

  testWidgets('backup', (t) => shot(t, 'backup', (_, store) async => BackupScreen(store: store)));

  testWidgets(
    'home dark',
    (t) => shot(t, 'home_dark', (_, store) async => HomeScreen(store: store), brightness: Brightness.dark),
  );

  testWidgets('home empty', (t) async {
    await shot(t, 'home_empty', (repo, store) async {
      await repo.db.delete('posts');
      await repo.db.delete('folders', where: "id != 'unsorted'");
      await store.reload();
      return HomeScreen(store: store);
    });
  });

  testWidgets('folder', (t) async {
    await shot(t, 'folder_light', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    });
  });

  testWidgets('folder dark', (t) async {
    await shot(t, 'folder_dark', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Travel');
      return FolderScreen(store: store, folderId: f.id);
    }, brightness: Brightness.dark);
  });

  testWidgets('search', (t) async {
    await shot(
      t,
      'search',
      (_, store) async => SearchScreen(store: store),
      after: () => t.enterText(find.byType(TextField), 'in'),
    );
  });

  testWidgets('folder editor', (t) async {
    await shot(
      t,
      'folder_editor',
      (_, store) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => showFolderEditor(context), child: const Text('open')),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('settings', (t) async {
    await shot(t, 'settings', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return AccountScreen(store: s);
    });
  });

  testWidgets('incoming call', (t) async {
    await shot(t, 'call_incoming', (_, store) async {
      store.calls
        ..peer = const Person(id: 'ben', name: 'Ben Okafor', username: 'ben')
        ..video = true
        ..phase = CallPhase.incoming;
      return Stack(
        children: [
          Scaffold(appBar: AppBar(title: const Text('Chats'))),
          Positioned.fill(child: CallOverlay(calls: store.calls)),
        ],
      );
    });
  });

  testWidgets('voice call ringing', (t) async {
    await shot(t, 'call_outgoing', (_, store) async {
      store.calls
        ..peer = const Person(id: 'ana', name: 'Ana Lee', username: 'ana')
        ..id = 'c1'
        ..caller = true
        ..phase = CallPhase.outgoing;
      return CallOverlay(calls: store.calls);
    });
  });

  testWidgets('group call ringing', (t) async {
    await shot(t, 'call_group_incoming', (_, store) async {
      store.calls
        ..peer = const Person(id: 'ana', name: 'Ana Lee', username: 'ana')
        ..group = true
        ..title = 'Dinner club'
        ..video = true
        ..phase = CallPhase.incoming;
      return Stack(
        children: [
          Scaffold(appBar: AppBar(title: const Text('Chats'))),
          Positioned.fill(child: CallOverlay(calls: store.calls)),
        ],
      );
    });
  });

  testWidgets('group call', (t) async {
    await shot(t, 'call_group', (_, store) async {
      store.calls
        ..peer = const Person(id: 'me', name: 'Nermin')
        ..id = 'g1'
        ..group = true
        ..title = 'Dinner club'
        ..phase = CallPhase.active
        ..startedAt = DateTime.now().subtract(const Duration(minutes: 3, seconds: 7))
        ..peersOverride = const [
          CallPeerView(person: Person(id: 'ana', name: 'Ana Lee'), connected: true),
          CallPeerView(person: Person(id: 'ben', name: 'Ben Okafor'), connected: true),
          CallPeerView(person: Person(id: 'cid', name: 'Cid Park')),
        ];
      return CallOverlay(calls: store.calls);
    });
  });

  testWidgets('calls in a chat', (t) async {
    await shot(t, 'call_log', (_, store) async {
      Message call(int id, String sender, Map<String, Object?> a, String text) => Message(
        id: id,
        conversationId: 'chat',
        sender: Person(id: sender, name: sender == 'me' ? 'You' : 'Ben Okafor'),
        kind: 'call',
        text: text,
        attachment: Attachment({'type': 'call', ...a}),
        clientId: null,
        createdAt: DateTime(2026, 12, 17, 12, id),
        deleted: false,
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Ben Okafor')),
        body: ListView(
          children: [
            CallLogRow(store: store, message: call(1, 'ben', {'video': true, 'status': 'ended', 'seconds': 65}, 'Video call · 1:05')),
            CallLogRow(store: store, message: call(2, 'ben', {'video': false, 'status': 'missed', 'seconds': 0}, 'Missed voice call')),
            CallLogRow(store: store, message: call(3, 'me', {'video': false, 'status': 'declined', 'seconds': 0}, 'Declined voice call')),
            CallLogRow(store: store, message: call(4, 'me', {'video': false, 'status': 'ended', 'seconds': 312}, 'Voice call · 5:12')),
          ],
        ),
      );
    });
  });

  testWidgets('mentions in a group', (t) async {
    await shot(t, 'mentions', (_, store) async {
      Widget bubble(bool mine, String text, List<({String at, bool me})> mentions) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: mine ? const Color(0xFF5B5BD6) : const Color(0xFFECECF1),
            borderRadius: BorderRadius.circular(18),
          ),
          child: LinkText(
            text,
            mentions: mentions,
            style: TextStyle(color: mine ? Colors.white : Colors.black87, fontSize: 15),
          ),
        ),
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Dinner club')),
        body: ListView(
          children: [
            bubble(false, 'Hey @Ben Okafor and @Cid Park, dinner at 8?', [(at: '@Ben Okafor', me: true), (at: '@Cid Park', me: false)]),
            bubble(true, '@Ana Lee yes! I booked https://example.com/table', [(at: '@Ana Lee', me: false)]),
          ],
        ),
      );
    });
  });

  testWidgets('message ticks', (t) async {
    await shot(t, 'ticks', (_, _) async {
      Widget row(String text, Receipt r) => Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [Text(text), const SizedBox(width: 6), Ticks(receipt: r)],
        ),
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Ticks')),
        body: Column(
          children: [row('Sent', Receipt.sent), row('Delivered', Receipt.delivered), row('Read', Receipt.read)],
        ),
      );
    });
  });

  testWidgets('sign in', (t) => shot(t, 'sign_in', (_, store) async => SignInScreen(auth: store.auth)));

  testWidgets(
    'sign in dark',
    (t) => shot(t, 'sign_in_dark', (_, store) async => SignInScreen(auth: store.auth), brightness: Brightness.dark),
  );

  testWidgets('sign up', (t) => shot(t, 'sign_up', (_, store) async => SignUpScreen(auth: store.auth)));

  testWidgets('confirm dialog', (t) async {
    await shot(
      t,
      'dialog_confirm',
      (_, store) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => confirm(
                context,
                icon: Icons.delete_outline_rounded,
                title: 'Delete this saved post?',
                message: 'It is removed from Swoopsy only. The original post is not affected.',
                confirmLabel: 'Delete',
                destructive: true,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('delete folder', (t) async {
    await shot(
      t,
      'dialog_delete_folder',
      (_, store) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => deleteFolderFlow(context, store, store.folders.firstWhere((f) => f.name == 'Recipes')),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('custom reminder', (t) async {
    await shot(
      t,
      'reminder_sheet',
      (_, store) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => pickReminder(context), child: const Text('open')),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('folder expanded', (t) async {
    await shot(t, 'folder_expanded', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () => t.tap(find.text('Show more').first));
  });

  testWidgets('onboarding', (t) => shot(t, 'onboarding', (_, _) async => OnboardingScreen(onDone: () {})));

  testWidgets('tidy', (t) async {
    await shot(t, 'tidy', (repo, store) async {
      await repo.db.rawUpdate(
        "UPDATE posts SET folder_id = 'unsorted' WHERE author IN ('ramenlab', 'coach.dani', 'movewithnicole')",
      );
      await store.reload();
      return TidyScreen(store: _withApi(store, repo));
    });
  });

  testWidgets('ai search', (t) async {
    await shot(
      t,
      'search_ai',
      (repo, store) async => SearchScreen(store: _withApi(store, repo)),
      after: () async {
        await t.enterText(find.byType(TextField), 'easy dinner');
        await t.pump(const Duration(milliseconds: 300));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await t.pump();
        await t.tap(find.text('Search by meaning'));
      },
    );
  });

  testWidgets('selection', (t) async {
    await shot(t, 'folder_selecting', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () => t.longPress(find.textContaining('@ramenlab')));
  });

  testWidgets('import folder', (t) async {
    await shot(
      t,
      'share_import',
      (repo, _) => shareSheet(
        repo,
        link:
            '📁 Trip ideas — shared from Swoopsy\nhttps://youtu.be/dQw4w9WgXcQ\nhttps://vimeo.com/76979871\n'
            'https://www.instagram.com/reel/XYZ123/',
      ),
    );
  });

  testWidgets('post details', (t) async {
    await shot(t, 'post_details', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () async {
      await t.tap(find.bySemanticsLabel('Post actions').last);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.text('Details'));
    });
  });

  testWidgets('post menu', (t) async {
    await shot(t, 'post_menu', (repo, store) async {
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () => t.tap(find.bySemanticsLabel('Post actions').last));
  });

  testWidgets('post with several photos', (t) async {
    await shot(t, 'post_gallery', (repo, store) async {
      await repo.db.update(
        'posts',
        {'media': jsonEncode(['https://img.example/1.jpg', 'https://img.example/2.jpg', 'https://img.example/3.jpg', 'https://img.example/4.jpg'])},
        where: "author = 'pasta.grannies'",
      );
      await store.reload();
      final f = store.folders.firstWhere((f) => f.name == 'Recipes');
      return FolderScreen(store: store, folderId: f.id);
    }, after: () async {
      await t.tap(find.bySemanticsLabel('Post actions').last);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.text('Details'));
    });
  });

  testWidgets('profile', (t) async {
    await shot(t, 'profile', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showProfile(context, s, '00000000-0000-4000-8000-000000000002'),
              child: const Text('Open profile'),
            ),
          ),
        ),
      );
    }, after: () => t.tap(find.text('Open profile')));
  });

  testWidgets('profile of a stranger', (t) async {
    await shot(
      t,
      'profile_stranger',
      (repo, store) async {
        final s = _withApi(store, repo);
        await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
        return ProfileScreen(store: s, userId: '00000000-0000-4000-8000-000000000003');
      },
    );
  });

  testWidgets('own profile tab', (t) async {
    await shot(t, 'profile_own', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return MainShell(store: s);
    }, after: () => t.tap(find.text('Profile')));
  });

  testWidgets('own profile, all folders', (t) async {
    await shot(t, 'profile_own_all', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return MainShell(store: s);
    }, after: () async {
      await t.tap(find.text('Profile'));
      for (var i = 0; i < 3; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await t.pump(const Duration(milliseconds: 300));
      }
      await t.tap(find.textContaining('All folders'));
    });
  });

  testWidgets('edit profile', (t) async {
    await shot(t, 'profile_edit', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return ProfileScreen(store: s);
    }, after: () => t.tap(find.text('Edit profile')));
  });

  testWidgets('bottom bar', (t) async {
    await shot(t, 'tabs_home', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return MainShell(store: s);
    });
  });

  testWidgets('back on home asks again', (t) async {
    await shot(t, 'back_to_exit', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return MainShell(store: s);
    }, after: () async {
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Press back again to exit'), findsOneWidget);
    });
  });

  testWidgets('folders tab', (t) async {
    await shot(t, 'tabs_folders', (repo, store) async {
      final s = _withApi(store, repo);
      await s.auth.signUp(name: 'Nermin', email: 'nermin@example.com', password: 'secret1');
      return MainShell(store: s);
    }, after: () => t.tap(find.text('Folders').last));
  });

  testWidgets('chat links', (t) async {
    await shot(t, 'chat_links', (_, store) async {
      Widget side(bool mine, Widget child) =>
          Align(alignment: mine ? Alignment.centerRight : Alignment.centerLeft, child: child);
      return Scaffold(
        appBar: AppBar(title: const Text('Ana Lee')),
        body: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            side(
              false,
              LinkPreviewCard(
                store: store,
                mine: false,
                preview: const LinkPreview({
                  'url': 'https://www.instagram.com/p/ABC123/',
                  'site': 'Instagram',
                  'title': 'Pasta Grannies',
                  'description': 'Creamy garlic butter pasta in 15 minutes #pasta #dinner',
                  'image': 'https://img.example/2.jpg',
                  'platform': 'instagram',
                  'author': 'pasta.grannies',
                  'photos': 5,
                }),
              ),
            ),
            const SizedBox(height: 12),
            side(
              true,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(color: const Color(0xFF5B5BD6), borderRadius: BorderRadius.circular(18)),
                child: const LinkText(
                  'This one https://en.wikipedia.org/wiki/Pasta',
                  style: TextStyle(color: Colors.white, fontSize: 15),
                ),
              ),
            ),
            const SizedBox(height: 4),
            side(
              true,
              LinkPreviewCard(
                store: store,
                mine: true,
                preview: const LinkPreview({
                  'url': 'https://en.wikipedia.org/wiki/Pasta',
                  'site': 'en.wikipedia.org',
                  'title': 'Pasta - Wikipedia',
                  'description': 'Pasta is a type of food typically made from an unleavened dough of wheat flour.',
                  'image': 'https://img.example/3.jpg',
                }),
              ),
            ),
          ],
        ),
      );
    });
  });

  Future<Uint8List> picture(Color a, Color b, int w, int h) async {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    canvas.drawRect(rect, Paint()..shader = LinearGradient(colors: [a, b]).createShader(rect));
    final img = await rec.endRecording().toImage(w, h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  testWidgets('chat media and reactions', (t) async {
    await shot(t, 'chat_media', (_, store) async {
      final me = store.social.me;
      final beach = await picture(const Color(0xFFFF9A5A), const Color(0xFF5B5BD6), 300, 200);
      final park = await picture(const Color(0xFF34C759), const Color(0xFF0A84FF), 200, 260);
      final pasta = await picture(const Color(0xFFFFD60A), const Color(0xFFFF453A), 240, 240);
      MediaItem photo(Uint8List b, int w, int h) => MediaItem({'kind': 'image', 'url': '', 'width': w, 'height': h, '_bytes': b});
      final clip = MediaItem({'kind': 'video', 'url': '', 'width': 200, 'height': 260, 'duration': 74, '_bytes': park});
      final gif = MediaItem({'kind': 'gif', 'url': '', 'width': 240, 'height': 240, '_bytes': pasta});
      Widget side(bool mine, Widget child) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Padding(padding: const EdgeInsets.only(bottom: 10), child: child),
      );
      Widget chips(List<Reaction> r) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: ReactionChips(reactions: r, me: me, onTap: (_) {}),
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Ana Lee')),
        body: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            side(
              false,
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MediaGrid(items: [photo(beach, 300, 200)], onOpen: (_) {}),
                  chips(const [Reaction('❤️', ['a', 'b']), Reaction('😮', ['c'])]),
                ],
              ),
            ),
            side(
              true,
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  MediaGrid(items: [photo(beach, 300, 200), clip], onOpen: (_) {}),
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(color: const Color(0xFF5B5BD6), borderRadius: BorderRadius.circular(18)),
                    child: const Text('From the weekend', style: TextStyle(color: Colors.white, fontSize: 15)),
                  ),
                  chips([Reaction('😂', [me])]),
                ],
              ),
            ),
            side(
              false,
              MediaGrid(
                items: [photo(pasta, 240, 240), photo(beach, 300, 200), clip, photo(park, 200, 260), gif],
                onOpen: (_) {},
              ),
            ),
            side(true, MediaGrid(items: [gif], onOpen: (_) {}, maxWidth: 180)),
            side(true, MediaGrid(items: [photo(park, 200, 260)], onOpen: (_) {}, progress: 0.4, maxWidth: 180)),
          ],
        ),
        bottomNavigationBar: StagedTray(items: [
          StagedMedia(kind: 'image', length: beach.length, open: () => Stream.value(beach), bytes: beach, width: 300, height: 200),
          StagedMedia(kind: 'video', length: 1, open: () => const Stream.empty(), bytes: park, duration: 12),
        ], onRemove: (_) {}),
      );
    });
  });

  testWidgets('chat replies', (t) async {
    await shot(t, 'chat_replies', (_, store) async {
      final me = store.social.me;
      const ana = Person(id: 'ana', name: 'Ana Lee', username: 'ana');
      final mePerson = Person(id: me, name: 'You', username: null);
      final pasta = await picture(const Color(0xFFFFD60A), const Color(0xFFFF453A), 240, 240);
      Widget bubble(bool mine, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: mine ? const Color(0xFF5B5BD6) : const Color(0xFFECECF1),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Text(text, style: TextStyle(color: mine ? Colors.white : Colors.black87, fontSize: 15)),
      );
      Widget reply(bool mine, ReplyTo q, String text) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [QuoteBox(quote: q, me: me, onTap: () {}), const SizedBox(height: 3), bubble(mine, text)],
          ),
        ),
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Ana Lee')),
        body: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            reply(
              true,
              const ReplyTo(id: 1, sender: ana, kind: 'text', text: 'Pizza or tacos tonight? I can pick some up on the way home', attachment: null, deleted: false),
              'Tacos! 🌮',
            ),
            reply(
              false,
              ReplyTo(
                id: 2,
                sender: mePerson,
                kind: 'media',
                text: '',
                attachment: Attachment({
                  'type': 'media',
                  'items': [
                    {'kind': 'image', 'url': '', '_bytes': pasta},
                  ],
                }),
                deleted: false,
              ),
              'That looks amazing',
            ),
            reply(false, const ReplyTo(id: 3, sender: ana, kind: 'text', text: '', attachment: null, deleted: true), 'Never mind 😅'),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: ReplyBar(
            quote: const ReplyTo(id: 1, sender: ana, kind: 'text', text: 'Pizza or tacos tonight?', attachment: null, deleted: false),
            me: me,
            onClose: () {},
          ),
        ),
      );
    });
  });

  testWidgets('message sheet', (t) async {
    await shot(
      t,
      'chat_message_sheet',
      (_, _) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => messageSheet(
                context,
                canReact: true,
                current: '😂',
                actions: const [
                  Option('delete', Icons.delete_outline_rounded, 'Delete', 'Removes it for everyone', destructive: true),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('gif sheet without search', (t) async {
    await shot(
      t,
      'chat_gif_sheet',
      (_, _) async => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                showDragHandle: true,
                isScrollControlled: true,
                builder: (_) => GifSheet(search: (_) async => (enabled: false, gifs: const <Gif>[])),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      after: () => t.tap(find.text('open')),
    );
  });

  testWidgets('folder without previews', (t) async {
    await shot(t, 'folder_no_previews', (repo, store) async {
      await repo.db.update('posts', {'thumbnail_url': null});
      await store.reload();
      final f = store.folders.firstWhere((f) => f.name == 'Travel');
      return FolderScreen(store: store, folderId: f.id);
    });
  });

  testWidgets('share by ai', (t) async {
    await shot(t, 'share_ai', (repo, _) async {
      // An author Swoopsy has not seen before, so the folder comes from the AI.
      await repo.db.update('posts', {'author': 'someone.else'}, where: "author = 'pasta.grannies'");
      return shareSheet(repo);
    });
  });

  testWidgets('share', (t) => shot(t, 'share_light', (repo, _) => shareSheet(repo)));

  testWidgets('share dark', (t) => shot(t, 'share_dark', (repo, _) => shareSheet(repo), brightness: Brightness.dark));

  testWidgets('share picker', (t) async {
    await shot(t, 'share_picker', (repo, _) => shareSheet(repo), after: () => t.tap(find.text('Change')));
  });

  testWidgets('share duplicate', (t) async {
    await shot(t, 'share_duplicate', (repo, _) => shareSheet(repo, link: 'https://www.instagram.com/reel/SEED4/'));
  });

  testWidgets('share saved', (t) async {
    await shot(t, 'share_saved', (repo, _) => shareSheet(repo), after: () => t.tap(find.text('Save')));
  });
}
