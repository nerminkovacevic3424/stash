// Blocking, public folders and Explore, and phone notifications. Runs against
// a real Postgres: set TEST_DATABASE_URL to an empty database (tables are dropped).
import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, createVerify } from 'node:crypto';
import { connect } from '../lib/db.js';
process.env.AUTH_RATE_LIMIT = '1000';
const { createServer } = await import('../server.js');

const url = process.env.TEST_DATABASE_URL;
const skip = url ? false : 'TEST_DATABASE_URL not set';

let db, server, base;

// A stand-in for Google: hands out an access token and records each FCM send.
const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const account = {
  project_id: 'swoopsy-test',
  client_email: 'push@swoopsy-test.iam.gserviceaccount.com',
  private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }),
};
const sent = [];
let goneToken = null;
async function fakeGoogle(u, init) {
  if (u === 'https://oauth2.googleapis.com/token') {
    const jwt = new URLSearchParams(init.body).get('assertion');
    const [h, p, sig] = jwt.split('.');
    const valid = createVerify('RSA-SHA256').update(`${h}.${p}`).verify(publicKey, sig, 'base64url');
    assert.ok(valid, 'JWT is signed with the service account key');
    assert.equal(JSON.parse(Buffer.from(p, 'base64url')).iss, account.client_email);
    return new Response(JSON.stringify({ access_token: 'access-1', expires_in: 3600 }), { status: 200 });
  }
  assert.equal(u, 'https://fcm.googleapis.com/v1/projects/swoopsy-test/messages:send');
  assert.equal(init.headers.authorization, 'Bearer access-1');
  const { message } = JSON.parse(init.body);
  if (message.token === goneToken) return new Response('{"error":{"status":"NOT_FOUND","message":"UNREGISTERED"}}', { status: 404 });
  sent.push(message);
  return new Response('{}', { status: 200 });
}

before(async () => {
  if (skip) return;
  db = connect(url);
  await db.query(
    'drop table if exists chat_media_chunks, chat_media, message_reactions, push_tokens, folder_follows, public_folders, blocks, messages, conversation_members, conversations, folder_members, friendships, posts, folders, email_tokens, sessions, users cascade; drop sequence if exists sync_seq, messages_id_seq',
  );
  await db.migrate();
  server = createServer({ db, mail: async () => {}, push: { serviceAccount: JSON.stringify(account), fetchImpl: fakeGoogle } });
  await new Promise((r) => server.listen(0, r));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  server?.hub.closeAll();
  server?.closeAllConnections?.();
  server?.close();
  await db?.end();
});

async function call(path, { body, token, method = 'POST' } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token && { authorization: `Bearer ${token}` }) },
    body: method === 'GET' ? undefined : JSON.stringify(body ?? {}),
  });
  return { status: res.status, json: await res.json().catch(() => null) };
}
const ok = async (p, opts) => {
  const r = await call(p, opts);
  assert.equal(r.status, 200, `${p}: ${JSON.stringify(r.json)}`);
  return r.json;
};
const get = (p, token) => ok(p, { token, method: 'GET' });

let n = 0;
async function signUp(name) {
  const r = await ok('/v1/auth/register', { body: { name, email: `${name.toLowerCase()}${n++}@example.com`, password: 'secret123' } });
  return { token: r.token, id: r.user.id };
}
async function befriend(a, b) {
  await ok('/v1/friends/request', { token: a.token, body: { userId: b.id } });
  await ok('/v1/friends/request', { token: b.token, body: { userId: a.id } });
}
async function folderWithPost(u, id, name) {
  const now = Date.now();
  await ok('/v1/sync/push', { token: u.token, body: { table: 'folders', rows: [{ id, name, emoji: '🌮', sort_order: 0, created_at: now, updated_at: now }] } });
  await ok('/v1/sync/push', {
    token: u.token,
    body: { table: 'posts', rows: [{ id: `${id}-p`, url: `https://youtube.com/watch?v=${id}`, source_url: `https://youtu.be/${id}`, platform: 'youtube', folder_id: id, note: 'private note', created_at: now, updated_at: now }] },
  });
}
const waitUntil = async (fn, ms = 2000) => {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (await fn()) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  assert.fail('timed out');
};

test('public folders show in Explore and can be followed', { skip }, async () => {
  const ana = await signUp('Ana');
  const ben = await signUp('Ben');
  await folderWithPost(ana, 'tacos', 'Taco Tuesday');
  await folderWithPost(ana, 'secret', 'Private stuff');

  // Private by default: not in Explore, not readable.
  assert.equal((await ok('/v1/explore', { token: ben.token, body: {} })).folders.length, 0);
  assert.equal((await call('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'secret' } })).status, 404);

  await ok('/v1/share/public', { token: ana.token, body: { folderId: 'tacos', public: true } });
  const ex = await ok('/v1/explore', { token: ben.token, body: { sort: 'new' } });
  assert.deepEqual(ex.folders.map((f) => f.name), ['Taco Tuesday']);
  assert.equal(ex.folders[0].owner.name, 'Ana');
  assert.equal(ex.folders[0].count, 1);
  assert.equal(ex.folders[0].following, false);
  // Your own public folders are not in your Explore.
  assert.equal((await ok('/v1/explore', { token: ana.token, body: {} })).folders.length, 0);
  // Search by folder or owner name.
  assert.equal((await ok('/v1/explore', { token: ben.token, body: { query: 'taco' } })).folders.length, 1);
  assert.equal((await ok('/v1/explore', { token: ben.token, body: { query: 'zzz' } })).folders.length, 0);

  // Anyone can read it, notes stay private, and it cannot be changed.
  const view = await ok('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos' } });
  assert.equal(view.folder.role, 'public');
  assert.equal(view.folder.public, true);
  assert.equal(view.posts.length, 1);
  assert.equal(view.posts[0].note, undefined);
  assert.equal((await call('/v1/share/add', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos', post: { url: 'https://x.com/a' } } })).status, 403);

  // Following puts it in Ben's shared list and counts for Ana.
  await ok('/v1/explore/follow', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos' } });
  const list = await get('/v1/share/folders', ben.token);
  assert.deepEqual(list.shared.map((f) => [f.name, f.role]), [['Taco Tuesday', 'follower']]);
  assert.deepEqual((await get('/v1/share/folders', ana.token)).public, { tacos: 1 });
  assert.equal((await ok('/v1/explore', { token: ben.token, body: { sort: 'popular' } })).folders[0].followers, 1);

  // Anyone can open Ana's profile without being her friend: only her public folders show.
  const { profile } = await ok('/v1/social/profile', { token: ben.token, body: { userId: ana.id } });
  assert.equal(profile.state, 'none');
  assert.ok(!Number.isNaN(Date.parse(profile.joinedAt)));
  assert.deepEqual(profile.publicFolders.map((f) => [f.name, f.count, f.followers, f.following, f.shared]), [['Taco Tuesday', 1, 1, true, false]]);
  assert.deepEqual(profile.publicFolders[0].covers, []);

  await ok('/v1/explore/unfollow', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos' } });
  assert.equal((await get('/v1/share/folders', ben.token)).shared.length, 0);

  // Going private again drops followers and hides it.
  await ok('/v1/explore/follow', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos' } });
  await ok('/v1/share/public', { token: ana.token, body: { folderId: 'tacos', public: false } });
  assert.equal((await get('/v1/share/folders', ben.token)).shared.length, 0);
  assert.equal((await ok('/v1/explore', { token: ben.token, body: {} })).folders.length, 0);
  assert.equal((await call('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'tacos' } })).status, 404);

  // Only the owner can make a folder public.
  assert.equal((await call('/v1/share/public', { token: ben.token, body: { folderId: 'tacos', public: true } })).status, 404);
});

test('blocking hides you, ends the friendship and stops sharing', { skip }, async () => {
  const ana = await signUp('Anna');
  const cid = await signUp('Cid');
  await befriend(ana, cid);
  await folderWithPost(ana, 'shared', 'Shared one');
  await folderWithPost(ana, 'pub', 'Public one');
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'shared', userId: cid.id, role: 'viewer' } });
  await ok('/v1/share/public', { token: ana.token, body: { folderId: 'pub', public: true } });
  await ok('/v1/explore/follow', { token: cid.token, body: { ownerId: ana.id, folderId: 'pub' } });
  const { conversation } = await ok('/v1/chat/direct', { token: cid.token, body: { userId: ana.id } });

  await ok('/v1/friends/block', { token: ana.token, body: { userId: cid.id } });
  assert.deepEqual((await get('/v1/friends/blocked', ana.token)).blocked.map((p) => p.name), ['Cid']);

  // Friendship, sharing and following are gone.
  assert.equal((await get('/v1/friends', cid.token)).friends.length, 0);
  assert.equal((await get('/v1/share/folders', cid.token)).shared.length, 0);
  // Cid cannot find Ana, ask again, open her folders or write to her.
  assert.equal((await ok('/v1/friends/search', { token: cid.token, body: { query: 'Anna' } })).people.length, 0);
  assert.equal((await call('/v1/friends/request', { token: cid.token, body: { userId: ana.id } })).status, 404);
  assert.equal((await ok('/v1/explore', { token: cid.token, body: {} })).folders.some((f) => f.ownerId === ana.id), false);
  assert.equal((await call('/v1/share/posts', { token: cid.token, body: { ownerId: ana.id, folderId: 'pub' } })).status, 404);
  assert.equal((await call('/v1/chat/send', { token: cid.token, body: { conversationId: conversation.id, text: 'hi?' } })).status, 403);
  // Ana cannot ask Cid either until she unblocks.
  assert.equal((await call('/v1/friends/request', { token: ana.token, body: { userId: cid.id } })).status, 404);

  await ok('/v1/friends/unblock', { token: ana.token, body: { userId: cid.id } });
  assert.equal((await ok('/v1/friends/search', { token: cid.token, body: { query: 'Anna' } })).people.length, 1);
  assert.equal((await ok('/v1/friends/request', { token: cid.token, body: { userId: ana.id } })).state, 'outgoing');
});

test('phones get notifications for messages and friend requests', { skip }, async () => {
  const ana = await signUp('Ana');
  const ben = await signUp('Ben');
  await ok('/v1/push/register', { token: ben.token, body: { token: 'ben-phone', platform: 'android' } });
  await ok('/v1/push/register', { token: ben.token, body: { token: 'ben-old-phone' } });
  goneToken = 'ben-old-phone';

  await ok('/v1/friends/request', { token: ana.token, body: { userId: ben.id } });
  await waitUntil(() => sent.some((m) => m.token === 'ben-phone' && m.data.type === 'friends'));
  assert.match(sent.at(-1).notification.body, /Ana wants to be friends/);
  // The uninstalled phone's token was dropped.
  await waitUntil(async () => (await db.query(`select 1 from push_tokens where token = 'ben-old-phone'`)).rows.length === 0);

  await ok('/v1/friends/request', { token: ben.token, body: { userId: ana.id } });
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  sent.length = 0;
  await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'Dinner at 8?' } });
  await waitUntil(() => sent.length === 1);
  assert.deepEqual(
    { title: sent[0].notification.title, body: sent[0].notification.body, data: sent[0].data, token: sent[0].token },
    { title: 'Ana', body: 'Dinner at 8?', data: { type: 'message', conversationId: conversation.id }, token: 'ben-phone' },
  );
  // The sender's own phones are not notified.
  await ok('/v1/push/register', { token: ana.token, body: { token: 'ana-phone' } });
  sent.length = 0;
  await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, attachment: { type: 'post', url: 'https://youtu.be/x' } } });
  await waitUntil(() => sent.length === 1);
  assert.equal(sent[0].token, 'ben-phone');
  assert.equal(sent[0].notification.body, 'Sent a post');

  // Signing out on the phone stops them.
  await ok('/v1/push/unregister', { token: ben.token, body: { token: 'ben-phone' } });
  sent.length = 0;
  await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'hello?' } });
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(sent.length, 0);
});
