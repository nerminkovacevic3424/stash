import 'dart:convert';
import 'dart:io' show Directory, Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stash/data/repo.dart';
import 'package:stash/data/store.dart';
import 'package:stash/models.dart';
import 'package:stash/services/api.dart';
import 'package:stash/services/auth.dart';

/// A stand-in for the accounts API, enough to drive the app's side.
class FakeServer {
  final users = <String, Map<String, Object?>>{}; // email -> user
  final sessions = <String, String>{}; // token -> email
  final rows = <String, Map<String, Map<String, dynamic>>>{'folders': {}, 'posts': {}};
  var seq = 0;
  var n = 0;

  Map<String, Object?> _public(Map<String, Object?> u) => {
    'id': u['id'],
    'email': u['email'],
    'name': u['name'],
    'emailVerified': false,
  };

  late final client = MockClient((req) async {
    final body = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;
    final token = req.headers['authorization']?.replaceFirst('Bearer ', '');
    http.Response ok(Object o) => http.Response.bytes(utf8.encode(jsonEncode(o)), 200);
    http.Response err(int s, String m) => http.Response(jsonEncode({'error': m}), s);
    String start(String email) {
      final t = 'token${n++}';
      sessions[t] = email;
      return t;
    }

    switch (req.url.path) {
      case '/v1/auth/register':
        final email = (body['email'] as String).toLowerCase();
        if (users.containsKey(email)) return err(409, 'An account with this email already exists.');
        users[email] = {'id': 'u${users.length}', 'email': email, 'name': body['name'], 'password': body['password']};
        return ok({'token': start(email), 'user': _public(users[email]!)});
      case '/v1/auth/login':
        final u = users[(body['email'] as String).toLowerCase()];
        if (u == null || u['password'] != body['password']) return err(401, 'Wrong email or password');
        return ok({'token': start(u['email'] as String), 'user': _public(u)});
    }
    final email = sessions[token];
    if (email == null) return err(401, 'Please sign in again.');
    final user = users[email]!;
    switch (req.url.path) {
      case '/v1/auth/me':
        return ok({'user': _public(user)});
      case '/v1/auth/logout':
        sessions.remove(token);
        return ok({'ok': true});
      case '/v1/auth/delete':
        if (body['password'] != user['password']) return err(403, 'That password is not right');
        users.remove(email);
        sessions.removeWhere((_, e) => e == email);
        return ok({'ok': true});
      case '/v1/sync/push':
        for (final r in (body['rows'] as List).cast<Map<String, dynamic>>()) {
          rows[body['table']]!['${user['id']}/${r['id']}'] = {...r, 'seq': ++seq, 'uid': user['id']};
        }
        return ok({'ok': true});
      case '/v1/sync/pull':
        final after = body['after'] as int;
        final list =
            rows[body['table']]!.values.where((r) => r['uid'] == user['id'] && (r['seq'] as int) > after).toList()
              ..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
        return ok({'rows': list, 'next': list.isEmpty ? after : list.last['seq'], 'more': false});
    }
    return err(404, 'not found');
  });
}

Future<Store> device(FakeServer server) async {
  // A file per device: in-memory databases opened by path are one shared instance.
  final dir = Directory.systemTemp.createTempSync('swoopsy');
  final repo = await Repo.open(path: '${dir.path}/stash.db', factory: databaseFactoryFfiNoIsolate);
  return Store(
    repo,
    api: Api(client: server.client, baseUrl: 'http://server'),
  );
}

Future<void> save(Store s, String url) => s.repo.insertPost(
  link: LinkInfo(url: url, platform: Platform2.other),
  sourceUrl: url,
  folderId: unsortedId,
);

Future<List<String>> urls(Store s) async => [for (final p in await s.repo.posts()) p.url]..sort();

void main() {
  sqfliteFfiInit();

  test('a guest library moves into the new account and reaches the other device', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.auth.load();
    expect(phone.auth.signedIn, isFalse);

    await phone.auth.continueAsGuest();
    expect(phone.auth.user!.isGuest, isTrue);
    expect(phone.auth.hasAccount, isFalse);
    await save(phone, 'https://example.com/a');
    expect(await phone.sync.sync(), isFalse); // guests do not sync

    await phone.auth.signUp(name: 'Nermin', email: 'Me@Example.com', password: 'secret123');
    expect(phone.auth.user!.email, 'me@example.com');
    await phone.sync.sync();
    expect(await phone.sync.unsynced(), 0);

    // The web app, signed in to the same account, gets it.
    final web = await device(server);
    await web.auth.load();
    await web.auth.signIn('me@example.com', 'secret123');
    await web.sync.sync();
    expect(await urls(web), ['https://example.com/a']);

    // And a save on the web shows up on the phone.
    await save(web, 'https://example.com/b');
    await web.sync.sync();
    expect(await phone.sync.sync(), isTrue);
    expect(await urls(phone), ['https://example.com/a', 'https://example.com/b']);

    // The session survives a restart.
    final again = Auth(phone.repo, phone.api);
    await again.load();
    expect(again.user?.name, 'Nermin');
    expect(again.hasAccount, isTrue);
  });

  test('signing out clears the device; another account never sees the library', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.auth.load();
    await phone.auth.signUp(name: 'A', email: 'a@example.com', password: 'secret123');
    await save(phone, 'https://example.com/a');

    expect(await phone.signOut(), isTrue);
    expect(phone.auth.signedIn, isFalse);
    expect(await urls(phone), isEmpty);
    expect(server.sessions, isEmpty);

    await phone.auth.signUp(name: 'B', email: 'b@example.com', password: 'secret123');
    await phone.sync.sync();
    expect(await urls(phone), isEmpty);

    // A signs back in and gets the library from the server.
    await phone.signOut();
    await phone.auth.signIn('a@example.com', 'secret123');
    await phone.sync.sync();
    expect(await urls(phone), ['https://example.com/a']);
  });

  test('a session the server dropped signs the device out', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.auth.load();
    await phone.auth.signUp(name: 'A', email: 'a@example.com', password: 'secret123');
    server.sessions.clear(); // e.g. the password was changed elsewhere
    await phone.auth.refresh();
    expect(phone.auth.signedIn, isFalse);
  });

  test('wrong password and offline give readable errors', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.auth.load();
    await phone.auth.signUp(name: 'A', email: 'a@example.com', password: 'secret123');
    await phone.signOut();
    await expectLater(
      phone.auth.signIn('a@example.com', 'nope'),
      throwsA(isA<AuthError>().having((e) => e.message, 'message', 'Wrong email or password')),
    );
    final offline = Auth(
      phone.repo,
      Api(client: MockClient((_) async => throw Exception('no network')), baseUrl: 'http://server'),
    );
    await expectLater(offline.signIn('a@example.com', 'secret123'), throwsA(isA<AuthError>()));
  });

  test('deleting the account removes it and the library on this device', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.auth.load();
    await phone.auth.signUp(name: 'A', email: 'a@example.com', password: 'secret123');
    await save(phone, 'https://example.com/a');
    await expectLater(phone.deleteAccount('wrong'), throwsA(isA<AuthError>()));
    await phone.deleteAccount('secret123');
    expect(phone.auth.signedIn, isFalse);
    expect(await urls(phone), isEmpty);
    expect(server.users, isEmpty);
  });

  test('someone signed in with the old on-device accounts carries on as a guest', () async {
    final server = FakeServer();
    final phone = await device(server);
    await phone.repo.setKv('auth_user', '{"email":"demo@stash.app","name":"Demo"}');
    await phone.repo.setKv('auth_accounts', '{"x":{"hash":"..."}}');
    await phone.auth.load();
    expect(phone.auth.user?.isGuest, isTrue);
    expect(await phone.repo.kv('auth_accounts'), isNull);
  });

  test('validators', () {
    expect(Auth.validateEmail('nope'), isNotNull);
    expect(Auth.validateEmail('a@b.co'), isNull);
    expect(Auth.validatePassword('1234567'), isNotNull);
    expect(Auth.validatePassword('12345678'), isNull);
  });

  // Against a real backend: SWOOPSY_TEST_BACKEND=http://localhost:8787 flutter test test/accounts_test.dart
  final backend = Platform.environment['SWOOPSY_TEST_BACKEND'];
  test('end to end with a real server: phone and web stay in step', () async {
    final email = 'e2e${DateTime.now().microsecondsSinceEpoch}@example.com';
    Future<Store> real() async {
      final s = await device(FakeServer());
      return Store(s.repo, api: Api(baseUrl: backend));
    }

    final phone = await real();
    await phone.auth.load();
    await phone.auth.continueAsGuest();
    await save(phone, 'https://example.com/1');
    await phone.auth.signUp(name: 'E2E', email: email, password: 'secret123');
    await phone.sync.sync();

    final web = await real();
    await web.auth.load();
    await web.auth.signIn(email, 'secret123');
    await web.sync.sync();
    expect(await urls(web), ['https://example.com/1']);

    final post = (await web.repo.posts()).single;
    await web.repo.setNote(post.id, 'from the web');
    await web.repo.deletePost(post.id);
    await save(web, 'https://example.com/2');
    await web.sync.sync();

    expect(await phone.sync.sync(), isTrue);
    expect(await urls(phone), ['https://example.com/2']);

    await web.deleteAccount('secret123');
    await expectLater(phone.sync.sync(), throwsA(isA<ApiError>()));
    expect(phone.auth.signedIn, isFalse);
  }, skip: backend == null ? 'SWOOPSY_TEST_BACKEND not set' : false);
}
