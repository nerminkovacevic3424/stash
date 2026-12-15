// Runs against a real Postgres. Set TEST_DATABASE_URL to an empty database
// (its tables are dropped and recreated), e.g.
//   TEST_DATABASE_URL=postgres://postgres@localhost:5432/swoopsy_test npm test
import test, { after, before } from 'node:test';
import assert from 'node:assert/strict';
import { connect } from '../lib/db.js';
process.env.AUTH_RATE_LIMIT = '1000';
const { createServer } = await import('../server.js');

const url = process.env.TEST_DATABASE_URL;
const skip = url ? false : 'TEST_DATABASE_URL not set';

let db, server, base;
const mails = [];

before(async () => {
  if (skip) return;
  db = connect(url);
  await db.query('drop table if exists chat_media_chunks, chat_media, message_reactions, push_tokens, folder_follows, public_folders, blocks, messages, conversation_members, conversations, folder_members, friendships, posts, folders, email_tokens, sessions, users cascade; drop sequence if exists sync_seq, messages_id_seq');
  await db.migrate();
  server = createServer({ db, mail: async (m) => mails.push(m) });
  await new Promise((r) => server.listen(0, r));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  server?.close();
  await db?.end();
});

async function call(path, { body, token, method = 'POST' } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token && { authorization: `Bearer ${token}` }) },
    body: method === 'GET' ? undefined : JSON.stringify(body ?? {}),
  });
  return { status: res.status, json: await res.json().catch(() => null), res };
}

const linkToken = (mail) => /token=([\w-]+)/.exec(mail.text)[1];
const tick = () => new Promise((r) => setTimeout(r, 20));

test('register, login, me, logout', { skip }, async () => {
  const reg = await call('/v1/auth/register', { body: { name: 'Ana', email: ' Ana@Example.com ', password: 'secret123' } });
  assert.equal(reg.status, 200);
  assert.equal(reg.json.user.email, 'ana@example.com');
  assert.equal(reg.json.user.emailVerified, false);

  assert.equal((await call('/v1/auth/register', { body: { email: 'ana@example.com', password: 'secret123' } })).status, 409);
  assert.equal((await call('/v1/auth/register', { body: { email: 'b@example.com', password: 'short' } })).status, 422);
  assert.equal((await call('/v1/auth/login', { body: { email: 'ana@example.com', password: 'wrong-pass' } })).status, 401);
  assert.equal((await call('/v1/auth/login', { body: { email: 'nobody@example.com', password: 'whatever1' } })).status, 401);

  const login = await call('/v1/auth/login', { body: { email: 'ANA@example.com', password: 'secret123' } });
  assert.equal(login.status, 200);
  const me = await call('/v1/auth/me', { method: 'GET', token: login.json.token });
  assert.equal(me.json.user.name, 'Ana');

  assert.equal((await call('/v1/auth/logout', { token: login.json.token })).status, 200);
  assert.equal((await call('/v1/auth/me', { method: 'GET', token: login.json.token })).status, 401);
  // The other device stays signed in.
  assert.equal((await call('/v1/auth/me', { method: 'GET', token: reg.json.token })).status, 200);
  assert.equal((await call('/v1/auth/me', { method: 'GET' })).status, 401);
});

test('email verification link', { skip }, async () => {
  mails.length = 0;
  const reg = await call('/v1/auth/register', { body: { name: 'Vee', email: 'vee@example.com', password: 'secret123' } });
  await tick();
  assert.equal(mails.length, 1);
  const page = await fetch(`${base}/auth/verify?token=${linkToken(mails[0])}`);
  assert.equal(page.status, 200);
  assert.match(await page.text(), /Email confirmed/);
  const me = await call('/v1/auth/me', { method: 'GET', token: reg.json.token });
  assert.equal(me.json.user.emailVerified, true);
  // Single use.
  assert.equal((await fetch(`${base}/auth/verify?token=${linkToken(mails[0])}`)).status, 400);
});

test('password reset through the emailed page signs every device out', { skip }, async () => {
  const reg = await call('/v1/auth/register', { body: { email: 'rose@example.com', password: 'secret123' } });
  mails.length = 0;
  assert.equal((await call('/v1/auth/forgot', { body: { email: 'rose@example.com' } })).status, 200);
  assert.equal((await call('/v1/auth/forgot', { body: { email: 'ghost@example.com' } })).status, 200);
  await tick();
  // The sign-up confirmation is sent in the background and may land here too.
  const resets = mails.filter((m) => /Reset/.test(m.subject));
  assert.equal(resets.length, 1);
  const token = linkToken(resets[0]);

  const form = await fetch(`${base}/auth/reset?token=${token}`);
  assert.match(await form.text(), /name="token" value="/);

  const post = (fields) =>
    fetch(`${base}/auth/reset`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(fields),
    });
  assert.equal((await post({ token, password: 'newpass123', confirm: 'different1' })).status, 422);
  const ok = await post({ token, password: 'newpass123', confirm: 'newpass123' });
  assert.equal(ok.status, 200);
  assert.match(await ok.text(), /Password changed/);
  assert.equal((await post({ token, password: 'again12345', confirm: 'again12345' })).status, 400);

  assert.equal((await call('/v1/auth/me', { method: 'GET', token: reg.json.token })).status, 401);
  assert.equal((await call('/v1/auth/login', { body: { email: 'rose@example.com', password: 'newpass123' } })).status, 200);
});

test('change password keeps this device, signs out others', { skip }, async () => {
  const a = await call('/v1/auth/register', { body: { email: 'cp@example.com', password: 'secret123' } });
  const b = await call('/v1/auth/login', { body: { email: 'cp@example.com', password: 'secret123' } });
  assert.equal((await call('/v1/auth/password', { token: a.json.token, body: { current: 'nope', next: 'secret456' } })).status, 403);
  assert.equal((await call('/v1/auth/password', { token: a.json.token, body: { current: 'secret123', next: 'secret456' } })).status, 200);
  assert.equal((await call('/v1/auth/me', { method: 'GET', token: a.json.token })).status, 200);
  assert.equal((await call('/v1/auth/me', { method: 'GET', token: b.json.token })).status, 401);
  const p = await call('/v1/auth/profile', { token: a.json.token, body: { name: '  New Name ' } });
  assert.equal(p.json.user.name, 'New Name');
});

const post = (id, updated_at, extra = {}) => ({
  id, url: `https://x.com/${id}`, source_url: `https://x.com/${id}`, platform: 'x', folder_id: 'unsorted',
  created_at: 1, updated_at, deleted: 0, favorite: 0, watched: 0, ...extra,
});

test('sync: push, pull with cursor, last write wins, accounts are separate', { skip }, async () => {
  const phone = (await call('/v1/auth/register', { body: { email: 'sync@example.com', password: 'secret123' } })).json.token;
  const web = (await call('/v1/auth/login', { body: { email: 'sync@example.com', password: 'secret123' } })).json.token;
  const other = (await call('/v1/auth/register', { body: { email: 'other@example.com', password: 'secret123' } })).json.token;

  const push = (token, table, rows) => call('/v1/sync/push', { token, body: { table, rows } });
  const pull = (token, table, after = 0, limit) => call('/v1/sync/pull', { token, body: { table, after, limit } });

  assert.equal((await push(phone, 'folders', [{ id: 'f1', name: 'Recipes', emoji: '🍳', created_at: 1, updated_at: 5 }])).status, 200);
  assert.equal((await push(phone, 'posts', [post('p1', 10), post('p2', 10), post('p2', 11, { note: 'newest' })])).status, 200);

  const first = await pull(web, 'posts');
  assert.equal(first.json.rows.length, 2);
  assert.equal(first.json.rows.find((r) => r.id === 'p2').note, 'newest');
  assert.equal(typeof first.json.rows[0].updated_at, 'number');
  const cursor = first.json.next;

  // An older copy does not overwrite a newer one.
  await push(web, 'posts', [post('p1', 3, { note: 'stale' })]);
  assert.equal((await pull(web, 'posts', cursor)).json.rows.length, 0);

  await push(web, 'posts', [post('p1', 20, { deleted: true })]);
  const next = await pull(phone, 'posts', cursor);
  assert.deepEqual(next.json.rows.map((r) => [r.id, r.deleted]), [['p1', true]]);

  // Paging.
  const page = await pull(phone, 'posts', 0, 1);
  assert.equal(page.json.rows.length, 1);
  assert.equal(page.json.more, true);

  assert.equal((await pull(other, 'posts')).json.rows.length, 0);
  assert.equal((await pull(other, 'folders')).json.rows.length, 0);
  // Photo lists: kept when an older app sends the row without one.
  const photos = JSON.stringify(['https://i.pinimg.com/736x/a.jpg', 'https://i.pinimg.com/736x/b.jpg', 'javascript:alert(1)']);
  await push(phone, 'posts', [post('p3', 30, { media: photos })]);
  await push(web, 'posts', [post('p3', 31, { note: 'from an old app' })]);
  const p3 = (await pull(web, 'posts')).json.rows.find((r) => r.id === 'p3');
  assert.equal(p3.note, 'from an old app');
  assert.deepEqual(JSON.parse(p3.media), ['https://i.pinimg.com/736x/a.jpg', 'https://i.pinimg.com/736x/b.jpg']);
  assert.equal((await push(phone, 'posts', [post('p4', 30, { media: '{oops' })])).status, 422);

  assert.equal((await pull(phone, 'users')).status, 422);
  assert.equal((await push(phone, 'posts', [{ id: 'bad' }])).status, 422);
  assert.equal((await pull(undefined, 'posts')).status, 401);
});

test('delete account removes the library', { skip }, async () => {
  const t = (await call('/v1/auth/register', { body: { email: 'bye@example.com', password: 'secret123' } })).json.token;
  await call('/v1/sync/push', { token: t, body: { table: 'posts', rows: [post('z', 1)] } });
  assert.equal((await call('/v1/auth/delete', { token: t, body: { password: 'wrong' } })).status, 403);
  assert.equal((await call('/v1/auth/delete', { token: t, body: { password: 'secret123' } })).status, 200);
  assert.equal((await call('/v1/auth/me', { method: 'GET', token: t })).status, 401);
  const { rows } = await db.query(`select count(*)::int n from posts p join users u on u.id = p.user_id where u.email = 'bye@example.com'`);
  assert.equal(rows[0].n, 0);
  assert.equal((await call('/v1/auth/login', { body: { email: 'bye@example.com', password: 'secret123' } })).status, 401);
});
