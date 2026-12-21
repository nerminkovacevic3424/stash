// Friends, shared folders, chat and live events. Runs against a real Postgres:
// set TEST_DATABASE_URL to an empty database (its tables are dropped).
import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { connect } from '../lib/db.js';
process.env.AUTH_RATE_LIMIT = '1000';
const { createServer } = await import('../server.js');

const url = process.env.TEST_DATABASE_URL;
const skip = url ? false : 'TEST_DATABASE_URL not set';

let db, server, base;

before(async () => {
  if (skip) return;
  db = connect(url);
  await db.query(
    'drop table if exists conversation_photos, chat_media_chunks, chat_media, message_reactions, qr_logins, avatars, push_tokens, folder_follows, public_folders, blocks, messages, conversation_members, conversations, folder_members, friendships, posts, folders, email_tokens, sessions, users cascade; drop sequence if exists sync_seq, messages_id_seq',
  );
  await db.migrate();
  await db.migrate(); // running it twice must be safe
  // Link previews come from a stand-in, so the tests never reach the internet.
  const previewer = async (link) =>
    link.includes('example.org') ? { url: link, site: 'example.org', title: 'Pasta night', description: 'Five recipes', image: 'https://example.org/p.jpg', platform: null, author: null } : null;
  // Cloudflare's relay is a stand-in too.
  const turn = async (u, o) => ({
    ok: true,
    json: async () => ({ iceServers: [{ urls: ['stun:stun.cloudflare.com:3478'] }, { urls: ['turn:turn.cloudflare.com:3478?transport=udp'], username: 'u', credential: o.headers.authorization }] }),
  });
  server = createServer({ db, mail: async () => {}, previewer, calls: { keyId: 'k', keyToken: 't', fetchImpl: turn, ringMs: 400 } });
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

async function signUp(name, email) {
  const r = await ok('/v1/auth/register', { body: { name, email, password: 'secret123' } });
  return { token: r.token, id: r.user.id, inviteCode: r.user.inviteCode };
}

/** Collects server-sent events for a user. */
function listen(token) {
  const events = [];
  const ctrl = new AbortController();
  const ready = (async () => {
    const res = await fetch(`${base}/v1/events`, { headers: { authorization: `Bearer ${token}` }, signal: ctrl.signal });
    assert.equal(res.status, 200);
    return res.body.getReader();
  })();
  const pump = ready.then(async (reader) => {
    const dec = new TextDecoder();
    let buf = '';
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) return;
        buf += dec.decode(value, { stream: true });
        let i;
        while ((i = buf.indexOf('\n\n')) >= 0) {
          const chunk = buf.slice(0, i);
          buf = buf.slice(i + 2);
          const type = /^event: (.*)$/m.exec(chunk)?.[1];
          const data = /^data: (.*)$/m.exec(chunk)?.[1];
          if (type) events.push({ type, data: JSON.parse(data ?? '{}') });
        }
      }
    } catch {}
  });
  return {
    events,
    async waitFor(type, pred = () => true) {
      for (let i = 0; i < 100; i++) {
        const e = events.find((x) => x.type === type && pred(x.data));
        if (e) return e;
        await new Promise((r) => setTimeout(r, 20));
      }
      throw new Error(`no ${type} event; got ${JSON.stringify(events)}`);
    },
    close() {
      ctrl.abort();
      return pump;
    },
  };
}

let ana, ben, cid;

test('usernames, search and invite links', { skip }, async () => {
  ana = await signUp('Ana Lee', 'ana@example.com');
  ben = await signUp('Ben', 'ben@example.com');
  cid = await signUp('Cid', 'cid@example.com');

  assert.equal((await call('/v1/social/username', { token: ana.token, body: { username: 'a' } })).status, 422);
  assert.equal((await call('/v1/social/username', { token: ana.token, body: { username: 'admin' } })).status, 409);
  const set = await ok('/v1/social/username', { token: ana.token, body: { username: '@Ana.Lee' } });
  assert.equal(set.user.username, 'ana.lee');
  assert.equal((await call('/v1/social/username', { token: ben.token, body: { username: 'ana.lee' } })).status, 409);
  await ok('/v1/social/username', { token: ben.token, body: { username: 'benny' } });

  // By username prefix and by name; never yourself.
  let r = await ok('/v1/friends/search', { token: ben.token, body: { query: '@ana' } });
  assert.deepEqual(r.people.map((p) => p.username), ['ana.lee']);
  assert.equal(r.people[0].state, 'none');
  assert.equal(r.people[0].email, undefined);
  r = await ok('/v1/friends/search', { token: ben.token, body: { query: 'lee' } });
  assert.equal(r.people.length, 1);
  r = await ok('/v1/friends/search', { token: ben.token, body: { query: 'ben' } });
  assert.equal(r.people.length, 0);
  // By exact email only.
  r = await ok('/v1/friends/search', { token: ben.token, body: { query: 'CID@example.com' } });
  assert.equal(r.people[0].id, cid.id);
  r = await ok('/v1/friends/search', { token: ben.token, body: { query: 'cid@example.co' } });
  assert.equal(r.people.length, 0);
  // LIKE wildcards are plain characters.
  r = await ok('/v1/friends/search', { token: ben.token, body: { query: '%%' } });
  assert.equal(r.people.length, 0);

  // Invite links work without signing in and can be replaced.
  const inv = await ok('/v1/social/invite', { body: { code: ana.inviteCode } });
  assert.equal(inv.person.username, 'ana.lee');
  assert.equal(inv.person.email, undefined);
  const reset = await ok('/v1/social/invite/reset', { token: ana.token });
  assert.notEqual(reset.user.inviteCode, ana.inviteCode);
  assert.equal((await call('/v1/social/invite', { body: { code: ana.inviteCode } })).status, 404);
  ana.inviteCode = reset.user.inviteCode;
});

test('friend requests: send, accept, decline, unfriend', { skip }, async () => {
  const live = listen(ben.token);
  await live.waitFor('hello');

  // Ana asks Ben by invite link.
  let r = await ok('/v1/friends/request', { token: cid.token, body: { code: ana.inviteCode } });
  assert.equal(r.state, 'outgoing');
  r = await ok('/v1/friends/request', { token: ana.token, body: { username: 'benny' } });
  assert.equal(r.state, 'outgoing');
  await live.waitFor('friends');
  assert.equal((await ok('/v1/social/summary', { token: ben.token, method: 'GET' })).requests, 1);

  let lists = await ok('/v1/friends', { token: ben.token, method: 'GET' });
  assert.deepEqual(lists.incoming.map((p) => p.id), [ana.id]);
  assert.equal((await call('/v1/friends/request', { token: ana.token, body: { userId: ana.id } })).status, 422);

  // Ben accepts by asking back.
  r = await ok('/v1/friends/request', { token: ben.token, body: { userId: ana.id } });
  assert.equal(r.state, 'friends');
  lists = await ok('/v1/friends', { token: ana.token, method: 'GET' });
  assert.deepEqual(lists.friends.map((p) => p.id), [ben.id]);
  assert.deepEqual(lists.incoming.map((p) => p.id), [cid.id]);

  // Ana declines Cid, then they become friends after all.
  await ok('/v1/friends/respond', { token: ana.token, body: { userId: cid.id, accept: false } });
  assert.equal((await ok('/v1/friends', { token: cid.token, method: 'GET' })).outgoing.length, 0);
  await ok('/v1/friends/request', { token: cid.token, body: { userId: ana.id } });
  await ok('/v1/friends/respond', { token: ana.token, body: { userId: cid.id, accept: true } });
  assert.equal((await ok('/v1/friends', { token: cid.token, method: 'GET' })).friends[0].id, ana.id);
  await live.close();
});

test('shared folders: view, collaborate, sync to the owner', { skip }, async () => {
  const now = Date.now();
  await ok('/v1/sync/push', {
    token: ana.token,
    body: { table: 'folders', rows: [{ id: 'f1', name: 'Recipes', emoji: '🍝', color: 2, sort_order: 0, created_at: now, updated_at: now }] },
  });
  await ok('/v1/sync/push', {
    token: ana.token,
    body: {
      table: 'posts',
      rows: [{ id: 'p1', url: 'https://youtube.com/watch?v=a', source_url: 'https://youtu.be/a', platform: 'youtube', folder_id: 'f1', note: 'my secret note', thumbnail_url: 'https://img/a.jpg', created_at: now, updated_at: now }],
    },
  });

  // Only friends, only your own folders.
  assert.equal((await call('/v1/share/set', { token: ben.token, body: { folderId: 'f1', userId: ana.id, role: 'viewer' } })).status, 404);
  const stranger = await signUp('Dee', 'dee@example.com');
  assert.equal((await call('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: stranger.id, role: 'viewer' } })).status, 403);
  assert.equal((await call('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1' } })).status, 404);

  const live = listen(ben.token);
  await live.waitFor('hello');
  const set = await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: ben.id, role: 'viewer' } });
  assert.deepEqual(set.members.map((m) => [m.id, m.role]), [[ben.id, 'viewer']]);
  await live.waitFor('shared');

  const list = await ok('/v1/share/folders', { token: ben.token, method: 'GET' });
  assert.equal(list.shared.length, 1);
  assert.equal(list.shared[0].name, 'Recipes');
  assert.equal(list.shared[0].count, 1);
  assert.deepEqual(list.shared[0].covers, ['https://img/a.jpg']);
  assert.deepEqual((await ok('/v1/share/folders', { token: ana.token, method: 'GET' })).mine, { f1: 1 });

  let view = await ok('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1' } });
  assert.equal(view.folder.role, 'viewer');
  assert.equal(view.posts.length, 1);
  assert.equal(view.posts[0].note, undefined, 'private notes stay private');

  // A viewer cannot change it.
  assert.equal((await call('/v1/share/add', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1', post: { url: 'https://x.com/b' } } })).status, 403);

  // The owner adding a post on their phone tells members.
  live.events.length = 0;
  await ok('/v1/sync/push', {
    token: ana.token,
    body: { table: 'posts', rows: [{ id: 'p2', url: 'https://tiktok.com/@x/video/2', source_url: 'https://tiktok.com/@x/video/2', platform: 'tiktok', folder_id: 'f1', created_at: now + 1, updated_at: now + 1 }] },
  });
  await live.waitFor('shared', (d) => d.folderId === 'f1');

  // As an editor Ben adds and removes; Ana's devices get it through sync.
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: ben.id, role: 'editor' } });
  const anaLive = listen(ana.token);
  await anaLive.waitFor('hello');
  const before = await ok('/v1/sync/pull', { token: ana.token, body: { table: 'posts', after: 0 } });
  const added = await ok('/v1/share/add', {
    token: ben.token,
    body: { ownerId: ana.id, folderId: 'f1', post: { url: 'https://instagram.com/p/xyz', platform: 'instagram', caption: 'Pasta' } },
  });
  assert.equal(added.existing, false);
  await anaLive.waitFor('sync');
  const pulled = await ok('/v1/sync/pull', { token: ana.token, body: { table: 'posts', after: before.next } });
  assert.deepEqual(pulled.rows.map((r) => [r.id, r.folder_id, r.caption]), [[added.id, 'f1', 'Pasta']]);
  // Adding the same link again is not a second copy.
  assert.equal((await ok('/v1/share/add', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1', post: { url: 'https://instagram.com/p/xyz' } } })).existing, true);

  view = await ok('/v1/share/posts', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1' } });
  assert.equal(view.posts.length, 3);
  assert.equal(view.posts.find((p) => p.id === added.id).addedBy.id, ben.id);

  const removed = await ok('/v1/share/remove', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1', postId: 'p1' } });
  assert.equal(removed.removed, true);
  const again = await ok('/v1/sync/pull', { token: ana.token, body: { table: 'posts', after: pulled.next } });
  assert.deepEqual(again.rows.map((r) => [r.id, r.deleted]), [['p1', true]]);
  // The removed post's newer updated_at wins over the device's copy.
  assert.ok(again.rows[0].updated_at > now);

  // Deleting the folder on the owner's device hides it from members.
  await ok('/v1/sync/push', {
    token: ana.token,
    body: { table: 'folders', rows: [{ id: 'f2', name: 'Trips', sort_order: 1, created_at: now, updated_at: now }] },
  });
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f2', userId: ben.id, role: 'viewer' } });
  assert.equal((await ok('/v1/share/folders', { token: ben.token, method: 'GET' })).shared.length, 2);
  await ok('/v1/sync/push', {
    token: ana.token,
    body: { table: 'folders', rows: [{ id: 'f2', name: 'Trips', sort_order: 1, created_at: now, updated_at: now + 5, deleted: true }] },
  });
  assert.equal((await ok('/v1/share/folders', { token: ben.token, method: 'GET' })).shared.length, 1);

  // Leaving, then unfriending, ends sharing.
  await ok('/v1/share/leave', { token: ben.token, body: { ownerId: ana.id, folderId: 'f1' } });
  assert.equal((await ok('/v1/share/folders', { token: ben.token, method: 'GET' })).shared.length, 0);
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: ben.id, role: 'viewer' } });
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: cid.id, role: 'viewer' } });
  assert.equal((await ok('/v1/share/members', { token: ana.token, body: { folderId: 'f1' } })).members.length, 2);
  await ok('/v1/share/set', { token: ana.token, body: { folderId: 'f1', userId: cid.id, role: null } });
  assert.equal((await ok('/v1/share/members', { token: ana.token, body: { folderId: 'f1' } })).members.length, 1);

  await live.close();
  await anaLive.close();
});

test('one-to-one chat', { skip }, async () => {
  // Only between friends.
  const dee = await ok('/v1/friends/search', { token: ana.token, body: { query: 'dee@example.com' } });
  assert.equal((await call('/v1/chat/direct', { token: ana.token, body: { userId: dee.people[0].id } })).status, 403);

  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const again = await ok('/v1/chat/direct', { token: ben.token, body: { userId: ana.id } });
  assert.equal(again.conversation.id, conversation.id, 'one chat per pair');
  assert.equal(conversation.canSend, true);

  const live = listen(ben.token);
  await live.waitFor('hello');
  const sent = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: '  hi Ben  ', clientId: 'c1' } });
  assert.equal(sent.message.text, 'hi Ben');
  assert.equal(sent.message.sender.id, ana.id);
  const ev = await live.waitFor('message');
  assert.equal(ev.data.message.id, sent.message.id);
  assert.equal(ev.data.message.preview, null, 'no link, no preview');


  // Ben's app is open, so it is delivered at once, but not read yet.
  const anaLive = listen(ana.token);
  await anaLive.waitFor('hello');
  const sentId = Number(sent.message.id);
  let mine = (await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' })).conversations[0];
  assert.ok(mine.deliveredUpTo >= sentId, 'delivered');
  assert.ok(mine.readUpTo < sentId, 'not read yet');
  await ok('/v1/chat/read', { token: ben.token, body: { conversationId: conversation.id, messageId: sent.message.id } });
  const seen = await anaLive.waitFor('receipt', (d) => d.readUpTo >= sentId);
  assert.equal(seen.data.conversationId, conversation.id);
  mine = (await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' })).conversations[0];
  assert.ok(mine.readUpTo >= sentId, 'read');
  await anaLive.close();

  // Typing: the other side sees who is writing; nothing is stored.
  await ok('/v1/chat/typing', { token: ana.token, body: { conversationId: conversation.id } });
  const typing = await live.waitFor('typing');
  assert.equal(typing.data.conversationId, conversation.id);
  assert.equal(typing.data.user.id, ana.id);
  assert.equal((await call('/v1/chat/typing', { token: cid.token, body: { conversationId: conversation.id } })).status, 404);

  // A retry with the same clientId is the same message.
  const retry = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'hi Ben', clientId: 'c1' } });
  assert.equal(retry.message.id, sent.message.id);

  await ok('/v1/chat/send', {
    token: ana.token,
    body: { conversationId: conversation.id, attachment: { type: 'post', url: 'https://youtube.com/watch?v=a', title: 'Pasta', platform: 'youtube' } },
  });
  let list = await ok('/v1/chat/conversations', { token: ben.token, method: 'GET' });
  assert.equal(list.conversations[0].unread, 1, 'Ben read the first one above');
  assert.equal((await ok('/v1/social/summary', { token: ben.token, method: 'GET' })).unread, 1);

  // A folder card only for folders you can see.
  assert.equal(
    (await call('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, attachment: { type: 'folder', ownerId: cid.id, folderId: 'nope' } } })).status,
    404,
  );
  await ok('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, attachment: { type: 'folder', ownerId: ana.id, folderId: 'f1', name: 'Recipes' } } });
  assert.equal((await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: '   ' } })).status, 422);

  // Replying counts as having read what came before.
  list = await ok('/v1/chat/conversations', { token: ben.token, method: 'GET' });
  assert.equal(list.conversations[0].unread, 0);
  assert.equal(list.conversations[0].lastMessage.kind, 'folder');
  assert.equal((await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' })).conversations[0].unread, 1);

  const page = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.deepEqual(page.messages.map((m) => m.kind), ['text', 'post', 'folder']);
  const older = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id, before: page.messages[1].id } });
  assert.equal(older.messages.length, 1);
  const newer = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id, after: page.messages[0].id } });
  assert.equal(newer.messages.length, 2);

  await ok('/v1/chat/read', { token: ana.token, body: { conversationId: conversation.id, messageId: page.messages[2].id } });
  list = await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' });
  assert.equal(list.conversations[0].unread, 0);

  // Strangers cannot read it; only the sender can delete a message.
  assert.equal((await call('/v1/chat/messages', { token: cid.token, body: { conversationId: conversation.id } })).status, 404);
  assert.equal((await call('/v1/chat/delete', { token: ben.token, body: { messageId: sent.message.id } })).status, 404);
  await ok('/v1/chat/delete', { token: ana.token, body: { messageId: sent.message.id } });
  const after = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.equal(after.messages[0].deleted, true);
  assert.equal(after.messages[0].text, '');

  // After unfriending the chat stays readable but closed.
  await ok('/v1/friends/remove', { token: ben.token, body: { userId: ana.id } });
  assert.equal((await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'still there?' } })).status, 403);
  list = await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' });
  assert.equal(list.conversations.find((c) => c.id === conversation.id).canSend, false);
  assert.equal((await ok('/v1/share/folders', { token: ben.token, method: 'GET' })).shared.length, 0, 'unfriending stops sharing');
  await live.close();

  // Friends again for the group test.
  await ok('/v1/friends/request', { token: ben.token, body: { userId: ana.id } });
  await ok('/v1/friends/respond', { token: ana.token, body: { userId: ben.id, accept: true } });
});

test('group chat: @mentions and a group photo', { skip }, async () => {
  const { conversation: g } = await ok('/v1/chat/group', { token: ana.token, body: { title: 'Mentions', memberIds: [ben.id] } });
  assert.equal(g.photo, null);

  // Only other members named in the text are kept: not the sender, not a stranger, not junk.
  const sent = await ok('/v1/chat/send', {
    token: ana.token,
    body: { conversationId: g.id, text: '@Ben Okafor dinner at 8?', mentions: [ben.id, ana.id, cid.id, 'nope', ben.id] },
  });
  assert.deepEqual(sent.message.mentions, [ben.id]);
  const { messages } = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: g.id } });
  assert.deepEqual(messages.at(-1).mentions, [ben.id]);
  // No "@" in the text, or a one-to-one chat: no mentions.
  assert.deepEqual((await ok('/v1/chat/send', { token: ana.token, body: { conversationId: g.id, text: 'hi', mentions: [ben.id] } })).message.mentions, []);
  const direct = (await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } })).conversation.id;
  assert.deepEqual((await ok('/v1/chat/send', { token: ana.token, body: { conversationId: direct, text: '@Ben hi', mentions: [ben.id] } })).message.mentions, []);

  // Group photo: admins only, checked like profile photos, shown to every member.
  const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  assert.equal((await call('/v1/chat/photo', { token: ben.token, body: { conversationId: g.id, image: png } })).status, 403);
  assert.equal((await call('/v1/chat/photo', { token: ana.token, body: { conversationId: g.id, image: Buffer.from('<svg/>').toString('base64') } })).status, 422);
  assert.equal((await call('/v1/chat/photo', { token: ana.token, body: { conversationId: direct, image: png } })).status, 422);
  const set = await ok('/v1/chat/photo', { token: ana.token, body: { conversationId: g.id, image: `data:image/png;base64,${png}` } });
  assert.match(set.conversation.photo, new RegExp(`^/v1/group-photos/${g.id}\\?v=1$`));
  assert.match(set.conversation.lastMessage.text, /changed the group photo/);
  const img = await fetch(base + set.conversation.photo);
  assert.equal(img.status, 200);
  assert.equal(img.headers.get('content-type'), 'image/png');
  const benSees = (await ok('/v1/chat/conversations', { token: ben.token, method: 'GET' })).conversations.find((c) => c.id === g.id);
  assert.equal(benSees.photo, set.conversation.photo);
  const again = await ok('/v1/chat/photo', { token: ana.token, body: { conversationId: g.id, image: png } });
  assert.match(again.conversation.photo, /\?v=2$/);

  const removed = await ok('/v1/chat/photo/remove', { token: ana.token, body: { conversationId: g.id } });
  assert.equal(removed.conversation.photo, null);
  assert.match(removed.conversation.lastMessage.text, /removed the group photo/);
  assert.equal((await fetch(base + set.conversation.photo)).status, 404);
});

test('profiles: bio and photo', { skip }, async () => {
  const set = await ok('/v1/auth/profile', { token: ana.token, body: { bio: '  Cooking and trains\n\n\n\nmostly  ' } });
  assert.equal(set.user.bio, 'Cooking and trains\n\nmostly');
  assert.equal(set.user.name, 'Ana Lee', 'leaving the name out keeps it');
  assert.equal(set.user.avatar, null);

  // A 1x1 PNG.
  const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  assert.equal((await call('/v1/profile/photo', { token: ana.token, body: { image: Buffer.from('<svg/>').toString('base64') } })).status, 422);
  assert.equal((await call('/v1/profile/photo', { token: ana.token, body: { image: Buffer.alloc(700 * 1024, 0xff).toString('base64') } })).status, 413);
  const withPhoto = await ok('/v1/profile/photo', { token: ana.token, body: { image: `data:image/png;base64,${png}` } });
  assert.match(withPhoto.user.avatar, new RegExp(`^/v1/avatars/${ana.id}\\?v=1$`));
  const img = await fetch(base + withPhoto.user.avatar);
  assert.equal(img.status, 200);
  assert.equal(img.headers.get('content-type'), 'image/png');
  assert.deepEqual(Buffer.from(await img.arrayBuffer()), Buffer.from(png, 'base64'));

  // Friends see the photo and bio; it shows next to Ana everywhere.
  const { profile } = await ok('/v1/social/profile', { token: ben.token, body: { userId: ana.id } });
  assert.equal(profile.bio, 'Cooking and trains\n\nmostly');
  assert.equal(profile.avatar, withPhoto.user.avatar);
  assert.equal(profile.state, 'friends');
  assert.equal((await ok('/v1/friends', { token: ben.token, method: 'GET' })).friends.find((f) => f.id === ana.id).avatar, withPhoto.user.avatar);
  assert.equal((await ok('/v1/social/profile', { token: ana.token, body: { userId: ana.id } })).profile.state, 'self');

  const removed = await ok('/v1/profile/photo/remove', { token: ana.token });
  assert.equal(removed.user.avatar, null);
  assert.equal((await fetch(base + withPhoto.user.avatar)).status, 404);
});

test('signing in on a computer with a QR code', { skip }, async () => {
  const start = await ok('/v1/auth/qr/start', {});
  assert.match(start.id, /^[A-Za-z0-9_-]{16,32}$/);
  assert.equal((await ok('/v1/auth/qr/poll', { body: { id: start.id, secret: start.secret } })).status, 'waiting');
  // The id alone (what the QR shows) is not enough.
  assert.equal((await ok('/v1/auth/qr/poll', { body: { id: start.id, secret: 'guess' } })).status, 'expired');
  assert.equal((await call('/v1/auth/qr/scan', { body: { id: start.id } })).status, 401, 'needs a signed-in phone');

  const scan = await ok('/v1/auth/qr/scan', { token: ben.token, body: { id: start.id } });
  assert.equal(typeof scan.device, 'string');
  assert.equal((await ok('/v1/auth/qr/poll', { body: { id: start.id, secret: start.secret } })).status, 'scanned');
  await ok('/v1/auth/qr/approve', { token: ben.token, body: { id: start.id } });
  assert.equal((await call('/v1/auth/qr/approve', { token: cid.token, body: { id: start.id } })).status, 404, 'approved once');

  const done = await ok('/v1/auth/qr/poll', { body: { id: start.id, secret: start.secret } });
  assert.equal(done.status, 'approved');
  assert.equal(done.user.id, ben.id);
  assert.equal((await ok('/v1/auth/me', { token: done.token, method: 'GET' })).user.id, ben.id);
  assert.equal((await ok('/v1/auth/qr/poll', { body: { id: start.id, secret: start.secret } })).status, 'expired', 'works once');

  // A code the phone turned down stops working.
  const other = await ok('/v1/auth/qr/start', {});
  await ok('/v1/auth/qr/cancel', { token: ben.token, body: { id: other.id } });
  assert.equal((await ok('/v1/auth/qr/poll', { body: { id: other.id, secret: other.secret } })).status, 'expired');
  assert.equal((await call('/v1/auth/qr/approve', { token: ben.token, body: { id: 'nope' } })).status, 404);
});

test('group chat: admins, members, leaving', { skip }, async () => {
  assert.equal((await call('/v1/chat/group', { token: ana.token, body: { title: 'x', memberIds: [] } })).status, 422);
  const { conversation: g } = await ok('/v1/chat/group', { token: ana.token, body: { title: 'Dinner club', memberIds: [ben.id] } });
  assert.equal(g.kind, 'group');
  assert.equal(g.role, 'admin');
  assert.equal(g.members.length, 2);
  assert.match(g.lastMessage.text, /created the group "Dinner club"/);

  // Ben is not an admin; Ana adds Cid (her friend).
  assert.equal((await call('/v1/chat/add', { token: ben.token, body: { conversationId: g.id, userIds: [cid.id] } })).status, 403);
  let r = await ok('/v1/chat/add', { token: ana.token, body: { conversationId: g.id, userIds: [cid.id] } });
  assert.equal(r.conversation.members.length, 3);
  await ok('/v1/chat/send', { token: cid.token, body: { conversationId: g.id, text: 'hello all' } });
  r = await ok('/v1/chat/rename', { token: ana.token, body: { conversationId: g.id, title: 'Pasta club' } });
  assert.equal(r.conversation.title, 'Pasta club');

  const live = listen(cid.token);
  await live.waitFor('hello');
  await ok('/v1/chat/remove', { token: ana.token, body: { conversationId: g.id, userId: cid.id } });
  await live.waitFor('conversation');
  assert.equal((await call('/v1/chat/messages', { token: cid.token, body: { conversationId: g.id } })).status, 404);
  await live.close();

  // When the only admin leaves, someone else becomes admin.
  await ok('/v1/chat/leave', { token: ana.token, body: { conversationId: g.id } });
  const ben1 = await ok('/v1/chat/conversations', { token: ben.token, method: 'GET' });
  const mine = ben1.conversations.find((c) => c.id === g.id);
  assert.equal(mine.role, 'admin');
  assert.equal(mine.members.length, 1);
  assert.equal((await call('/v1/chat/leave', { token: ben.token, body: { conversationId: mine.id } })).status, 200);
  assert.equal((await db.query('select count(*)::int n from conversations where id = $1', [g.id])).rows[0].n, 0, 'empty groups are removed');
  // One-to-one chats cannot be left.
  const direct = ben1.conversations.find((c) => c.kind === 'direct');
  assert.equal((await call('/v1/chat/leave', { token: ben.token, body: { conversationId: direct.id } })).status, 422);
});

test('links in chat messages get a preview', { skip }, async () => {
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const live = listen(ben.token);
  await live.waitFor('hello');
  // A link gets a preview a moment later, as the same message sent again.
  const linked = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'look https://example.org/pasta.', clientId: 'c-link' } });
  assert.equal(linked.message.preview, null);
  const update = await live.waitFor('message', (d) => d.message.id === linked.message.id && d.message.preview);
  assert.equal(update.data.message.preview.title, 'Pasta night');
  const withPreview = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.equal(withPreview.messages.find((m) => m.id === linked.message.id).preview.image, 'https://example.org/p.jpg');
  await ok('/v1/chat/delete', { token: ana.token, body: { messageId: linked.message.id } });
  const gone = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.equal(gone.messages.find((m) => m.id === linked.message.id).preview, null, 'deleting drops the preview');
  await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'https://unknown.example/x', clientId: 'c-nolink' } });
  await live.close();
});

test('reactions on messages', { skip }, async () => {
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const anaLive = listen(ana.token);
  await anaLive.waitFor('hello');
  const sent = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'Tacos tonight?', clientId: 'c-react' } });
  const mid = sent.message.id;
  assert.deepEqual(sent.message.reactions, []);

  let r = await ok('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: '❤️' } });
  assert.deepEqual(r.message.reactions, [{ emoji: '❤️', userIds: [ben.id] }]);
  const ev = await anaLive.waitFor('message', (d) => d.message.id === mid && d.message.reactions.length);
  assert.equal(ev.data.message.reactions[0].emoji, '❤️');

  // A different emoji replaces yours; the same one again takes it away.
  await ok('/v1/chat/react', { token: ana.token, body: { messageId: mid, emoji: '👍🏽' } });
  r = await ok('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: '👍🏽' } });
  assert.deepEqual(r.message.reactions, [{ emoji: '👍🏽', userIds: [ana.id, ben.id] }]);
  r = await ok('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: '👍🏽' } });
  assert.deepEqual(r.message.reactions, [{ emoji: '👍🏽', userIds: [ana.id] }]);
  const page = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.deepEqual(page.messages.find((m) => m.id === mid).reactions, [{ emoji: '👍🏽', userIds: [ana.id] }]);
  const list = await ok('/v1/chat/conversations', { token: ben.token, method: 'GET' });
  assert.deepEqual(list.conversations.find((c) => c.id === conversation.id).lastMessage.reactions, [{ emoji: '👍🏽', userIds: [ana.id] }]);

  // Only emoji, only members, not on deleted messages.
  assert.equal((await call('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: 'lol' } })).status, 422);
  assert.equal((await call('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: '❤️<script>' } })).status, 422);
  assert.equal((await call('/v1/chat/react', { token: cid.token, body: { messageId: mid, emoji: '❤️' } })).status, 404);
  assert.equal((await call('/v1/chat/react', { token: ben.token, body: { messageId: 999999, emoji: '❤️' } })).status, 404);
  await ok('/v1/chat/delete', { token: ana.token, body: { messageId: mid } });
  assert.equal((await call('/v1/chat/react', { token: ben.token, body: { messageId: mid, emoji: '❤️' } })).status, 422);
  const after = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.deepEqual(after.messages.find((m) => m.id === mid).reactions, []);
  await anaLive.close();
});

test('replying to a message', { skip }, async () => {
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const first = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'Pizza or tacos?', clientId: 'c-q1' } });
  const qid = first.message.id;
  assert.equal(first.message.replyTo, null);

  const r = await ok('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, text: 'Tacos!', replyTo: qid, clientId: 'c-r1' } });
  assert.equal(r.message.replyTo.id, qid);
  assert.equal(r.message.replyTo.text, 'Pizza or tacos?');
  assert.equal(r.message.replyTo.sender.id, ana.id);
  assert.equal(r.message.replyTo.deleted, false);
  // A retry returns the same reply.
  const again = await ok('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, text: 'Tacos!', replyTo: qid, clientId: 'c-r1' } });
  assert.equal(again.message.id, r.message.id);

  // Not to messages of other chats, unknown ones or system lines.
  const { conversation: other } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: cid.id } }).catch(() => ({ conversation: null }));
  if (other) {
    const o = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: other.id, text: 'elsewhere' } });
    assert.equal((await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'x', replyTo: o.message.id } })).status, 422);
  }
  assert.equal((await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'x', replyTo: 999999 } })).status, 422);
  assert.equal((await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'x', replyTo: 'nope' } })).status, 422);

  // The quote follows the original: deleted shows as deleted, with nothing of it left.
  await ok('/v1/chat/delete', { token: ana.token, body: { messageId: qid } });
  const page = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  const reply = page.messages.find((m) => m.id === r.message.id);
  assert.deepEqual({ ...reply.replyTo, sender: undefined }, { id: qid, kind: 'text', text: '', attachment: null, deleted: true, sender: undefined });
  assert.equal((await call('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, text: 'x', replyTo: qid } })).status, 422);
  // A deleted reply shows no quote.
  await ok('/v1/chat/delete', { token: ben.token, body: { messageId: r.message.id } });
  const after = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  assert.equal(after.messages.find((m) => m.id === r.message.id).replyTo, null);
});

test('photos, videos and GIFs in chats', { skip }, async () => {
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const upload = (token, bytes, conversationId = conversation.id) =>
    fetch(`${base}/v1/chat/upload?conversationId=${conversationId}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/octet-stream' },
      body: bytes,
    }).then(async (res) => ({ status: res.status, json: await res.json() }));

  // A small JPEG and a 1.3 MB "video" (three stored pieces).
  const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(2000, 7)]);
  const video = Buffer.alloc(1_300_000);
  video.write('ftypisom', 4, 'latin1');
  for (let i = 12; i < video.length; i++) video[i] = i % 251;
  const photo = await upload(ana.token, jpeg);
  assert.equal(photo.status, 200, JSON.stringify(photo.json));
  assert.equal(photo.json.media.kind, 'image');
  const clip = (await upload(ana.token, video)).json.media;
  assert.equal(clip.kind, 'video');
  assert.equal(clip.size, video.length);
  const cover = (await upload(ana.token, jpeg)).json.media;

  // Not something else, not by outsiders.
  assert.equal((await upload(ana.token, Buffer.from('hello there, not a picture'))).status, 415);
  assert.equal((await upload(cid.token, jpeg)).status, 404);
  assert.equal((await upload(ana.token, jpeg, 'nope')).status, 404);

  // Not served before it is sent.
  assert.equal((await fetch(`${base}${photo.json.media.url}`)).status, 404);

  const sent = await ok('/v1/chat/send', {
    token: ana.token,
    body: {
      conversationId: conversation.id,
      text: 'From the trip',
      clientId: 'c-media',
      attachment: {
        type: 'media',
        items: [
          { id: photo.json.media.id, width: 1200, height: 800 },
          { id: clip.id, width: 720, height: 1280, duration: 12, poster: cover.id },
          { source: 'giphy', url: 'https://media2.giphy.com/media/abc/200w.gif', width: 200, height: 150, title: 'Dance' },
        ],
      },
    },
  });
  const m = sent.message;
  assert.equal(m.kind, 'media');
  assert.equal(m.text, 'From the trip');
  assert.deepEqual(m.attachment.items.map((i) => i.kind), ['image', 'video', 'gif']);
  assert.equal(m.attachment.items[1].poster, `/v1/chat/media/${cover.id}`);
  assert.equal(m.attachment.items[1].duration, 12);
  // The same send again (a retry) is the same message, not an error.
  const retry = await ok('/v1/chat/send', {
    token: ana.token,
    body: { conversationId: conversation.id, clientId: 'c-media', attachment: { type: 'media', items: [{ id: photo.json.media.id }] } },
  });
  assert.equal(retry.message.id, m.id);
  // A file goes out once.
  assert.equal(
    (await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, attachment: { type: 'media', items: [{ id: photo.json.media.id }] } } })).status,
    422,
  );
  // Only GIPHY addresses for GIFs from search.
  assert.equal(
    (await call('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, attachment: { type: 'media', items: [{ source: 'giphy', url: 'https://evil.example/x.gif' }] } } })).status,
    422,
  );

  // Served whole, or the part a video player asks for.
  const whole = await fetch(`${base}${m.attachment.items[0].url}`);
  assert.equal(whole.status, 200);
  assert.equal(whole.headers.get('content-type'), 'image/jpeg');
  assert.deepEqual(Buffer.from(await whole.arrayBuffer()), jpeg);
  const part = await fetch(`${base}${clip.url}`, { headers: { range: 'bytes=524000-1048700' } });
  assert.equal(part.status, 206);
  assert.equal(part.headers.get('content-range'), `bytes 524000-1048700/${video.length}`);
  assert.deepEqual(Buffer.from(await part.arrayBuffer()), video.subarray(524000, 1048701));
  const tail = await fetch(`${base}${clip.url}`, { headers: { range: 'bytes=-100' } });
  assert.deepEqual(Buffer.from(await tail.arrayBuffer()), video.subarray(video.length - 100));
  assert.equal((await fetch(`${base}${clip.url}`, { headers: { range: 'bytes=9999999-' } })).status, 416);
  const all = await fetch(`${base}${clip.url}`);
  assert.deepEqual(Buffer.from(await all.arrayBuffer()), video);

  // Uploads never sent are cleared out after a day.
  const stray = (await upload(ana.token, jpeg)).json.media;
  await db.query(`update chat_media set created_at = now() - interval '2 days' where id = $1`, [stray.id]);
  await server.chat.media.sweep();
  assert.equal((await db.query(`select 1 from chat_media where id = $1`, [stray.id])).rows.length, 0);
  assert.equal((await db.query(`select 1 from chat_media where id = $1`, [clip.id])).rows.length, 1, 'sent files stay');

  // Deleting the message deletes its files.
  await ok('/v1/chat/delete', { token: ana.token, body: { messageId: m.id } });
  assert.equal((await fetch(`${base}${clip.url}`)).status, 404);
  assert.equal((await db.query(`select count(*)::int as n from chat_media_chunks`)).rows[0].n, 0);

  // GIF search is off without a key.
  assert.deepEqual(await ok('/v1/chat/gifs', { token: ana.token, body: { query: 'cats' } }), { enabled: false, gifs: [] });
});

test('messages and files are stored encrypted when a key is set', { skip }, async () => {
  const on = server.chat.cipher.on;
  const { conversation } = await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } });
  const sent = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, text: 'Secret pasta recipe https://example.org/x' } });
  await Promise.all(server.chat.pending);
  const raw = async (id) => (await db.query(`select body, attachment, preview from messages where id = $1`, [id])).rows[0];
  let r = await raw(sent.message.id);
  if (on) {
    assert.match(r.body, /^enc1:/);
    assert.ok(!r.body.includes('pasta'));
    assert.equal(typeof r.preview, 'string');
    assert.match(r.preview, /^enc1:/);
  } else {
    assert.equal(r.body, 'Secret pasta recipe https://example.org/x');
  }
  // Read back as normal, preview included.
  const page = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  const back = page.messages.find((m) => m.id === sent.message.id);
  assert.equal(back.text, 'Secret pasta recipe https://example.org/x');
  assert.equal(back.preview.title, 'Pasta night');

  // A file: stored pieces don't contain the bytes; it still downloads and seeks.
  const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(700 * 1024, 7), Buffer.from('MARKER-BYTES')]);
  const up = await (await fetch(`${base}/v1/chat/upload?conversationId=${conversation.id}`, { method: 'POST', headers: { authorization: `Bearer ${ana.token}` }, body: jpeg })).json();
  const media = await ok('/v1/chat/send', { token: ana.token, body: { conversationId: conversation.id, attachment: { type: 'media', items: [{ id: up.media.id }] } } });
  const pieces = (await db.query(`select data, enc from chat_media_chunks where media_id = $1 order by n`, [up.media.id])).rows;
  assert.equal(pieces.length, 2);
  for (const p of pieces) assert.equal(p.enc, on);
  assert.equal(pieces[1].data.includes(Buffer.from('MARKER-BYTES')), !on);
  r = await raw(media.message.id);
  if (on) assert.equal(typeof r.attachment, 'string');
  const url = base + media.message.attachment.items[0].url;
  assert.deepEqual(Buffer.from(await (await fetch(url)).arrayBuffer()), jpeg);
  const part = await fetch(url, { headers: { range: `bytes=${jpeg.length - 12}-` } });
  assert.equal(part.status, 206);
  assert.equal(Buffer.from(await part.arrayBuffer()).toString(), 'MARKER-BYTES');

  // Replies quote the encrypted message in the clear for the reader.
  const reply = await ok('/v1/chat/send', { token: ben.token, body: { conversationId: conversation.id, text: 'Yes', replyTo: sent.message.id } });
  assert.equal(reply.message.replyTo.text, 'Secret pasta recipe https://example.org/x');

  // Messages from before the key: encrypted in the background, still readable.
  const { rows: [old] } = await db.query(
    `insert into messages (conversation_id, sender_id, kind, body, attachment, preview) values ($1, $2, 'post', 'Old plain text', $3, $4) returning id`,
    [conversation.id, ana.id, JSON.stringify({ type: 'post', title: 'Old post' }), JSON.stringify({ title: 'Old preview' })],
  );
  await db.query(`update chat_media_chunks set data = $2, enc = false where media_id = $1 and n = 0`, [up.media.id, jpeg.subarray(0, 512 * 1024)]);
  const done = await server.chat.encryptExisting();
  r = await raw(old.id);
  if (on) {
    assert.ok(done.messages >= 1 && done.pieces >= 1);
    assert.match(r.body, /^enc1:/);
    assert.match(r.attachment, /^enc1:/);
    assert.match(r.preview, /^enc1:/);
    assert.equal((await server.chat.encryptExisting()).messages, 0); // nothing left
  } else {
    assert.deepEqual(done, { messages: 0, pieces: 0 });
  }
  const again = await ok('/v1/chat/messages', { token: ben.token, body: { conversationId: conversation.id } });
  const o = again.messages.find((m) => m.id === old.id);
  assert.equal(o.text, 'Old plain text');
  assert.equal(o.attachment.title, 'Old post');
  assert.equal(o.preview.title, 'Old preview');
  assert.deepEqual(Buffer.from(await (await fetch(url)).arrayBuffer()), jpeg);
});

test('voice and video calls', { skip }, async () => {
  // Two fresh friends with a one-to-one chat.
  const ana = await signUp('Ana Call', 'ana.calls@example.com');
  const ben = await signUp('Ben Call', 'ben.calls@example.com');
  await ok('/v1/friends/request', { token: ana.token, body: { userId: ben.id } });
  await ok('/v1/friends/request', { token: ben.token, body: { userId: ana.id } });
  const cid = (await ok('/v1/chat/direct', { token: ana.token, body: { userId: ben.id } })).conversation.id;
  const a = listen(ana.token);
  const b = listen(ben.token);
  await a.waitFor('hello');
  await b.waitFor('hello');

  // Ana rings Ben; both hear it, Ben's phone too.
  const started = await ok('/v1/calls/start', { token: ana.token, body: { conversationId: cid, video: true } });
  assert.equal(started.call.state, 'ringing');
  assert.equal(started.iceServers[1].credential, 'Bearer t');
  const ring = await b.waitFor('call', (d) => d.type === 'ring');
  assert.equal(ring.data.call.caller.id, ana.id);
  assert.equal(ring.data.call.video, true);
  assert.equal((await ok('/v1/calls/current', { token: ben.token })).call.id, started.call.id);
  // Nobody else can answer, and a second call while ringing is refused.
  assert.equal((await call('/v1/calls/answer', { token: ana.token, body: { callId: started.call.id } })).status, 403);
  assert.equal((await call('/v1/calls/start', { token: ben.token, body: { conversationId: cid } })).status, 409);

  const answered = await ok('/v1/calls/answer', { token: ben.token, body: { callId: started.call.id, device: 'phone-1' } });
  assert.equal(answered.call.state, 'active');
  assert.equal((await a.waitFor('call', (d) => d.type === 'answered')).data.device, 'phone-1');

  // Connection details pass to the other side only.
  await ok('/v1/calls/signal', { token: ana.token, body: { callId: started.call.id, data: { sdp: { type: 'offer', sdp: 'v=0' } } } });
  const sig = await b.waitFor('call', (d) => d.type === 'signal');
  assert.equal(sig.data.data.sdp.type, 'offer');
  assert.equal(a.events.some((e) => e.type === 'call' && e.data.type === 'signal'), false);

  await ok('/v1/calls/end', { token: ben.token, body: { callId: started.call.id } });
  const end = await a.waitFor('call', (d) => d.type === 'end');
  assert.equal(end.data.status, 'ended');
  const log = await a.waitFor('message', (d) => d.message.kind === 'call');
  assert.equal(log.data.message.sender.id, ana.id);
  assert.deepEqual({ ...log.data.message.attachment, seconds: 0 }, { type: 'call', video: true, status: 'ended', seconds: 0 });
  assert.match(log.data.message.text, /^Video call · 0:0\d$/);
  assert.equal((await ok('/v1/calls/current', { token: ben.token })).call, null);
  assert.equal((await call('/v1/calls/signal', { token: ana.token, body: { callId: started.call.id, data: {} } })).status, 404);

  // Unanswered: it stops ringing by itself and leaves a missed call.
  const second = await ok('/v1/calls/start', { token: ana.token, body: { conversationId: cid, video: false } });
  const missed = await b.waitFor('call', (d) => d.type === 'end' && d.call.id === second.call.id);
  assert.equal(missed.data.status, 'missed');
  const missedLog = await b.waitFor('message', (d) => d.message.kind === 'call' && d.message.attachment.status === 'missed');
  assert.equal(missedLog.data.message.text, 'Missed voice call');

  // Declined.
  const third = await ok('/v1/calls/start', { token: ana.token, body: { conversationId: cid } });
  await ok('/v1/calls/decline', { token: ben.token, body: { callId: third.call.id } });
  assert.equal((await a.waitFor('call', (d) => d.type === 'end' && d.call.id === third.call.id)).data.status, 'declined');

  // Only friends in one-to-one chats; strangers cannot see the call.
  const cleo = await signUp('Cleo', 'cleo.calls@example.com');
  assert.equal((await call('/v1/calls/start', { token: cleo.token, body: { conversationId: cid } })).status, 404);
  assert.equal((await call('/v1/calls/end', { token: cleo.token, body: { callId: third.call.id } })).status, 200);
  await a.close();
  await b.close();
});

test('group calls', { skip }, async () => {
  const ana = await signUp('Ana Group', 'ana.gcall@example.com');
  const ben = await signUp('Ben Group', 'ben.gcall@example.com');
  const cid = await signUp('Cid Group', 'cid.gcall@example.com');
  const dee = await signUp('Dee Group', 'dee.gcall@example.com');
  for (const p of [ben, cid]) {
    await ok('/v1/friends/request', { token: ana.token, body: { userId: p.id } });
    await ok('/v1/friends/request', { token: p.token, body: { userId: ana.id } });
  }
  const { conversation: g } = await ok('/v1/chat/group', { token: ana.token, body: { title: 'Call club', memberIds: [ben.id, cid.id] } });
  const [a, b, c, d] = [listen(ana.token), listen(ben.token), listen(cid.token), listen(dee.token)];
  for (const l of [a, b, c, d]) await l.waitFor('hello');

  // Ana starts it: Ben and Cid ring, Ana is in it alone.
  const started = await ok('/v1/calls/start', { token: ana.token, body: { conversationId: g.id, video: true, device: 'a1' } });
  const id = started.call.id;
  assert.equal(started.call.group, true);
  assert.deepEqual(started.call.participants, [ana.id]);
  assert.equal((await b.waitFor('call', (e) => e.type === 'ring')).data.call.id, id);
  await c.waitFor('call', (e) => e.type === 'ring');
  assert.equal((await ok('/v1/calls/current', { token: ben.token })).call.id, id);
  assert.equal((await ok('/v1/calls/current', { token: cid.token })).groupCalls[0].id, id);
  // Not in the group: cannot see, join or signal.
  assert.equal((await call('/v1/calls/answer', { token: dee.token, body: { callId: id } })).status, 404);
  assert.deepEqual((await ok('/v1/calls/current', { token: dee.token })).groupCalls, []);

  // Ben joins; everyone hears it, and starting again from the group joins the same call.
  const joined = await ok('/v1/calls/answer', { token: ben.token, body: { callId: id, device: 'b1' } });
  assert.deepEqual(joined.call.participants, [ana.id, ben.id]);
  assert.equal((await a.waitFor('call', (e) => e.type === 'joined')).data.userId, ben.id);
  assert.equal((await call('/v1/calls/answer', { token: ben.token, body: { callId: id } })).status, 409);
  const cidIn = await ok('/v1/calls/start', { token: cid.token, body: { conversationId: g.id, device: 'c1' } });
  assert.equal(cidIn.call.id, id);
  assert.equal(cidIn.call.participants.length, 3);

  // Signals go to the one person named, and say who sent them.
  await ok('/v1/calls/signal', { token: cid.token, body: { callId: id, to: ana.id, data: { sdp: { type: 'offer', sdp: 'v=0' } } } });
  const sig = await a.waitFor('call', (e) => e.type === 'signal');
  assert.equal(sig.data.from, cid.id);
  assert.equal(b.events.some((e) => e.type === 'call' && e.data.type === 'signal'), false);
  assert.equal((await call('/v1/calls/signal', { token: cid.token, body: { callId: id, to: dee.id, data: {} } })).status, 409);
  assert.equal((await call('/v1/calls/signal', { token: dee.token, body: { callId: id, to: ana.id, data: {} } })).status, 404);

  // Leaving keeps it going for the rest; the last two leaving ends it.
  await ok('/v1/calls/end', { token: ana.token, body: { callId: id } });
  assert.equal((await b.waitFor('call', (e) => e.type === 'left')).data.userId, ana.id);
  await ok('/v1/calls/end', { token: ben.token, body: { callId: id } });
  const end = await c.waitFor('call', (e) => e.type === 'end');
  assert.equal(end.data.status, 'ended');
  const log = await c.waitFor('message', (e) => e.message.kind === 'call');
  assert.equal(log.data.message.attachment.group, true);
  assert.match(log.data.message.text, /^Group video call · 0:0\d$/);
  assert.equal((await ok('/v1/calls/current', { token: cid.token })).call, null);

  // Nobody picks up (Ben declines): it ends by itself as missed.
  const lonely = await ok('/v1/calls/start', { token: ana.token, body: { conversationId: g.id } });
  await b.waitFor('call', (e) => e.type === 'ring' && e.call.id === lonely.call.id);
  await ok('/v1/calls/decline', { token: ben.token, body: { callId: lonely.call.id } });
  await b.waitFor('call', (e) => e.type === 'ring-end' && e.call.id === lonely.call.id);
  const over = await a.waitFor('call', (e) => e.type === 'end' && e.call.id === lonely.call.id);
  assert.equal(over.data.status, 'missed');
  assert.equal((await c.waitFor('message', (e) => e.message.attachment?.status === 'missed')).data.message.text, 'Missed group voice call');
  for (const l of [a, b, c, d]) await l.close();
});

test('events need a valid sign-in; deleting an account cleans up', { skip }, async () => {
  assert.equal((await fetch(`${base}/v1/events`)).status, 401);
  assert.equal((await fetch(`${base}/v1/events`, { headers: { authorization: 'Bearer nope' } })).status, 401);
  await ok('/v1/auth/delete', { token: ben.token, body: { password: 'secret123' } });
  const lists = await ok('/v1/friends', { token: ana.token, method: 'GET' });
  assert.equal(lists.friends.some((p) => p.id === ben.id), false);
  const convs = await ok('/v1/chat/conversations', { token: ana.token, method: 'GET' });
  const direct = convs.conversations.find((c) => c.kind === 'direct');
  assert.equal(direct.canSend, false);
  const msgs = await ok('/v1/chat/messages', { token: ana.token, body: { conversationId: direct.id } });
  assert.ok(msgs.messages.some((m) => m.sender === null), 'their messages stay, without a name');
});
