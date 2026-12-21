import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createHash } from 'node:crypto';
import { brotliCompressSync, gzipSync, constants as zlib } from 'node:zlib';
import { extractUrl, resolve } from './lib/urls.js';
import { fetchMetadata } from './lib/metadata.js';
import { suggestFolder } from './lib/suggest.js';
import { extractDetails, searchPosts, tidyLibrary } from './lib/assist.js';
import { connect } from './lib/db.js';
import { Accounts } from './lib/accounts.js';
import { Sync } from './lib/sync.js';
import { Hub } from './lib/hub.js';
import { Social } from './lib/social.js';
import { Sharing } from './lib/sharing.js';
import { Chat } from './lib/chat.js';
import { Calls } from './lib/calls.js';
import { Gifs } from './lib/chatmedia.js';
import { Cipher, parseKey } from './lib/crypt.js';
import { Push } from './lib/push.js';
import { QrLogin } from './lib/qr.js';
import { message, resetForm } from './lib/pages.js';

const PORT = Number(process.env.PORT || 8787);
const APP_KEY = process.env.APP_KEY || '';

/** Fixed-window counter: true once `key` has made more than `max` calls in `windowMs`. */
function limiter(max, windowMs) {
  const hits = new Map();
  setInterval(() => {
    const cutoff = Date.now() - windowMs;
    for (const [k, h] of hits) if (h.start < cutoff) hits.delete(k);
  }, windowMs).unref();
  return (key) => {
    const now = Date.now();
    const h = hits.get(key);
    if (!h || now - h.start > windowMs) {
      hits.set(key, { start: now, n: 1 });
      return false;
    }
    return ++h.n > max;
  };
}
const rateLimited = limiter(60, 60_000); // AI and preview calls, per IP
// Sign-in, sign-up and reset emails, per IP: slows down password guessing.
const authLimited = limiter(Number(process.env.AUTH_RATE_LIMIT || 30), 15 * 60_000);
// A first sync of a big library pages through many requests, so sync has
// its own, larger allowance per account.
const syncLimited = limiter(600, 60_000);
// Friends, sharing and chat, per account. Looking people up has a smaller
// allowance so it cannot be used to test many email addresses.
const socialLimited = limiter(300, 60_000);
const lookupLimited = limiter(30, 60_000);
// The sign-in page asks every two seconds whether the phone approved its code.
const pollLimited = limiter(120, 60_000);
// Photos and videos sent in chats, per account.
const uploadLimited = limiter(60, 10 * 60_000);

// Behind a host's load balancer every request arrives from the proxy, so the
// forwarded address is used instead. Only enable where a proxy really sets it.
const TRUST_PROXY = process.env.TRUST_PROXY === '1';
function clientIp(req) {
  const fwd = TRUST_PROXY ? String(req.headers['x-forwarded-for'] ?? '').split(',')[0].trim() : '';
  return fwd || req.socket.remoteAddress || '';
}

// The web app is served from a different origin than this API. There are no
// cookies or sessions here, so any origin may call it.
const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'content-type, x-app-key, authorization, range',
  'access-control-expose-headers': 'content-length, content-range, accept-ranges',
  'access-control-max-age': '86400',
};

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', ...CORS });
  res.end(JSON.stringify(body));
}

async function readBody(req, limit) {
  const chunks = [];
  let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > limit) throw Object.assign(new Error('body too large'), { status: 413 });
    chunks.push(c);
  }
  return Buffer.concat(chunks).toString('utf8');
}

async function readJson(req, limit = 256 * 1024) {
  const text = await readBody(req, limit);
  try {
    const body = JSON.parse(text || '{}');
    if (body && typeof body === 'object') return body;
  } catch {}
  throw Object.assign(new Error('invalid JSON'), { status: 400 });
}

/** Accepts either a clean `url` or the raw shared `text`. */
function urlFrom(body) {
  const url = extractUrl(typeof body.url === 'string' ? body.url : body.text);
  if (!url) throw Object.assign(new Error('no supported link found'), { status: 422 });
  return url;
}

// The built web app (flutter build web) lives in ./public and is served from
// the same origin as the API, so the browser needs no special permission.
const PUBLIC = fileURLToPath(new URL('./public/', import.meta.url));
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.css': 'text/css; charset=utf-8',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.svg': 'image/svg+xml',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
};

// Files are read and compressed once per process: they only change on deploy.
// main.dart.js alone is over 4 MB, so sending it uncompressed and re-reading it
// from disk on every visit made the web app slow to open.
const COMPRESSIBLE = new Set(['.html', '.js', '.mjs', '.json', '.wasm', '.css', '.svg', '.otf', '.ttf']);
const files = new Map(); // file -> Promise<{ body, br, gzip, etag }>

function loadFile(file) {
  let entry = files.get(file);
  if (!entry) {
    entry = readFile(join(PUBLIC, file)).then((body) => {
      const small = body.length < 1024 || !COMPRESSIBLE.has(extname(file));
      return {
        body,
        br: small ? null : brotliCompressSync(body, { params: { [zlib.BROTLI_PARAM_QUALITY]: 9 } }),
        gzip: small ? null : gzipSync(body, { level: 9 }),
        etag: `"${createHash('sha1').update(body).digest('base64url')}"`,
      };
    });
    entry.catch(() => files.delete(file)); // a missing file may appear later
    files.set(file, entry);
  }
  return entry;
}

async function serveStatic(path, req, res) {
  let rel;
  try {
    rel = decodeURIComponent(path).replace(/^\/+/, '');
  } catch {
    return send(res, 400, { error: 'bad path' });
  }
  if (rel.split(/[\\/]/).includes('..')) return send(res, 400, { error: 'bad path' });
  // A path with no file extension is a page inside the app: answer with the app itself.
  const file = rel === '' || !extname(rel) ? 'index.html' : rel;
  let f;
  try {
    f = await loadFile(file);
  } catch {
    return send(res, 404, { error: 'not found' });
  }
  // The entry files change on every release; everything else can be cached for a day.
  const fresh = file === 'index.html' || /^(flutter_bootstrap|flutter_service_worker|main\.dart|version)\b/.test(file);
  const headers = {
    'content-type': TYPES[extname(file)] ?? 'application/octet-stream',
    'cache-control': fresh ? 'no-cache' : 'public, max-age=86400',
    etag: f.etag,
    vary: 'accept-encoding',
  };
  // "no-cache" files are revalidated on each visit; unchanged ones cost a 304.
  if (req.headers['if-none-match'] === f.etag) {
    res.writeHead(304, headers);
    return res.end();
  }
  const accept = String(req.headers['accept-encoding'] ?? '');
  let body = f.body;
  if (f.br && /\bbr\b/.test(accept)) {
    body = f.br;
    headers['content-encoding'] = 'br';
  } else if (f.gzip && /\bgzip\b/.test(accept)) {
    body = f.gzip;
    headers['content-encoding'] = 'gzip';
  }
  headers['content-length'] = body.length;
  res.writeHead(200, headers);
  res.end(req.method === 'HEAD' ? undefined : body);
}

/** Runs an AI helper; on any failure logs it and answers with `fallback`. */
async function quiet(name, run, fallback) {
  try {
    return await run();
  } catch (err) {
    console.error(`${name} failed:`, err?.status ?? '', err?.message);
    return fallback;
  }
}

const routes = {
  'POST /v1/resolve': async (body) => {
    const link = await resolve(urlFrom(body));
    return { url: link.url, platform: link.platform, author: link.author, resolved: !link.needsResolve };
  },
  'POST /v1/metadata': async (body) => fetchMetadata(urlFrom(body)),
  'POST /v1/suggest': async (body) => {
    try {
      return await suggestFolder(body); // { description, suggestion }
    } catch (err) {
      console.error('suggest failed:', err?.status ?? '', err?.message);
      return { description: null, tags: [], suggestion: null }; // the app falls back to last-used / Unsorted
    }
  },
  'POST /v1/extract': (body) => quiet('extract', () => extractDetails(body), { points: [], place: null }),
  'POST /v1/search': (body) => quiet('search', () => searchPosts(body), { ids: [], failed: true }),
  'POST /v1/tidy': (body) => quiet('tidy', () => tidyLibrary(body), { merges: [], renames: [], moves: [], groups: [], failed: true }),
};

// ---- accounts and sync (only when DATABASE_URL is set) ----

const bearer = (req) => /^Bearer\s+(\S+)$/i.exec(String(req.headers.authorization ?? ''))?.[1];

/** Routes that need a database. `user` is set for every route not marked open. */
function accountRoutes(accounts, sync, { social, sharing, chat, push, qr, gifs, calls }) {
  const ua = (ctx) => ctx.req.headers['user-agent'];
  return {
    // Open: rate limited per IP.
    'POST /v1/auth/register': { open: true, run: (b, ctx) => accounts.register(b, ua(ctx)) },
    'POST /v1/auth/login': { open: true, run: (b, ctx) => accounts.login(b, ua(ctx)) },
    'POST /v1/auth/forgot': { open: true, run: (b) => accounts.forgotPassword(b) },
    'POST /v1/auth/reset': { open: true, run: (b) => accounts.resetPassword(b) },
    'POST /v1/auth/verify': { open: true, run: (b) => accounts.verifyEmail(b) },
    'POST /v1/auth/qr/start': { open: true, run: (b, ctx) => qr.start(ua(ctx)) },
    'POST /v1/auth/qr/poll': { open: true, poll: true, run: (b) => qr.poll(b) },
    'POST /v1/auth/qr/scan': { social: true, run: (b, { user }) => qr.scan(user, b) },
    'POST /v1/auth/qr/approve': { social: true, run: (b, { user }) => qr.approve(user, b) },
    'POST /v1/auth/qr/cancel': { social: true, run: (b, { user }) => qr.cancel(user, b) },
    'POST /v1/profile/photo': { social: true, photo: true, run: (b, { user }) => accounts.setPhoto(user, b) },
    'POST /v1/profile/photo/remove': { social: true, run: (b, { user }) => accounts.removePhoto(user) },
    'POST /v1/social/profile': { social: true, run: (b, { user }) => social.profile(user, b) },
    // Signed in.
    'GET /v1/auth/me': { run: (b, { user }) => ({ user: accounts.me(user) }) },
    'POST /v1/auth/logout': { run: (b, { user }) => accounts.logout(user) },
    'POST /v1/auth/profile': { run: (b, { user }) => accounts.updateProfile(user, b) },
    'POST /v1/auth/password': { run: (b, { user }) => accounts.changePassword(user, b) },
    'POST /v1/auth/verify/resend': { run: (b, { user }) => accounts.resendVerification(user) },
    'POST /v1/auth/delete': { run: (b, { user }) => accounts.deleteAccount(user, b) },
    'POST /v1/sync/pull': { sync: true, run: (b, { user }) => sync.pull(user.id, b) },
    'POST /v1/sync/push': {
      sync: true,
      big: true,
      run: async (b, { user }) => {
        const out = await sync.push(user.id, b);
        if (out.count) await sharing.changed(user.id);
        return out;
      },
    },

    // Profiles and friends.
    'POST /v1/social/invite': { open: true, run: (b) => social.inviteLookup(b) },
    'POST /v1/social/username': { social: true, run: (b, { user }) => social.setUsername(user, b) },
    'POST /v1/social/invite/reset': { social: true, run: (b, { user }) => social.resetInvite(user) },
    'GET /v1/social/summary': { social: true, run: (b, { user }) => social.summary(user) },
    'GET /v1/friends': { social: true, run: (b, { user }) => social.friends(user) },
    'POST /v1/friends/search': { lookup: true, run: (b, { user }) => social.search(user, b) },
    'POST /v1/friends/request': { lookup: true, run: (b, { user }) => social.request(user, b) },
    'POST /v1/friends/respond': { social: true, run: (b, { user }) => social.respond(user, b) },
    'POST /v1/friends/remove': { social: true, run: (b, { user }) => social.remove(user, b) },
    'GET /v1/friends/blocked': { social: true, run: (b, { user }) => social.blockedList(user) },
    'POST /v1/friends/block': { social: true, run: (b, { user }) => social.block(user, b) },
    'POST /v1/friends/unblock': { social: true, run: (b, { user }) => social.unblock(user, b) },

    // Shared folders.
    'GET /v1/share/folders': { social: true, run: (b, { user }) => sharing.list(user) },
    'POST /v1/share/members': { social: true, run: (b, { user }) => sharing.members(user, b) },
    'POST /v1/share/set': { social: true, run: (b, { user }) => sharing.setMember(user, b) },
    'POST /v1/share/posts': { social: true, run: (b, { user }) => sharing.posts(user, b) },
    'POST /v1/share/add': { social: true, run: (b, { user }) => sharing.add(user, b) },
    'POST /v1/share/remove': { social: true, run: (b, { user }) => sharing.remove(user, b) },
    'POST /v1/share/leave': { social: true, run: (b, { user }) => sharing.leave(user, b) },
    'POST /v1/share/public': { social: true, run: (b, { user }) => sharing.setPublic(user, b) },
    'POST /v1/explore': { social: true, run: (b, { user }) => sharing.explore(user, b) },
    'POST /v1/explore/follow': { social: true, run: (b, { user }) => sharing.follow(user, b) },
    'POST /v1/explore/unfollow': { social: true, run: (b, { user }) => sharing.unfollow(user, b) },

    // Phone notifications.
    'POST /v1/push/register': { social: true, run: (b, { user }) => push.register(user, b) },
    'POST /v1/push/unregister': { social: true, run: (b, { user }) => push.unregister(user, b) },

    // Chat.
    'GET /v1/chat/conversations': { social: true, run: (b, { user }) => chat.conversations(user) },
    'POST /v1/chat/direct': { social: true, run: (b, { user }) => chat.direct(user, b) },
    'POST /v1/chat/group': { social: true, run: (b, { user }) => chat.group(user, b) },
    'POST /v1/chat/messages': { social: true, run: (b, { user }) => chat.messages(user, b) },
    'POST /v1/chat/send': { social: true, run: (b, { user }) => chat.send(user, b) },
    'POST /v1/chat/read': { social: true, run: (b, { user }) => chat.read(user, b) },
    'POST /v1/chat/delivered': { social: true, run: (b, { user }) => chat.delivered(user, b) },
    'POST /v1/chat/typing': { social: true, run: (b, { user }) => chat.typing(user, b) },
    'POST /v1/chat/delete': { social: true, run: (b, { user }) => chat.deleteMessage(user, b) },
    'POST /v1/chat/rename': { social: true, run: (b, { user }) => chat.rename(user, b) },
    'POST /v1/chat/photo': { social: true, photo: true, run: (b, { user }) => chat.setGroupPhoto(user, b) },
    'POST /v1/chat/photo/remove': { social: true, run: (b, { user }) => chat.removeGroupPhoto(user, b) },
    'POST /v1/chat/add': { social: true, run: (b, { user }) => chat.addMembers(user, b) },
    'POST /v1/chat/remove': { social: true, run: (b, { user }) => chat.removeMember(user, b) },
    'POST /v1/chat/leave': { social: true, run: (b, { user }) => chat.leave(user, b) },
    'POST /v1/chat/react': { social: true, run: (b, { user }) => chat.react(user, b) },
    'POST /v1/chat/gifs': { social: true, run: (b) => gifs.search(b.query) },
    'POST /v1/calls/start': { social: true, run: (b, { user }) => calls.start(user, b) },
    'POST /v1/calls/current': { social: true, run: (b, { user }) => calls.current(user) },
    'POST /v1/calls/answer': { social: true, run: (b, { user }) => calls.answer(user, b) },
    'POST /v1/calls/decline': { social: true, run: (b, { user }) => calls.decline(user, b) },
    'POST /v1/calls/end': { social: true, run: (b, { user }) => calls.end(user, b) },
    'POST /v1/calls/signal': { social: true, run: (b, { user }) => calls.signal(user, b) },
  };
}

/** The pages linked from emails: confirm address, choose a new password. */
async function emailLinkPage(req, res, path, accounts) {
  const html = (status, body) => {
    res.writeHead(status, {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'referrer-policy': 'no-referrer',
      'x-frame-options': 'DENY',
    });
    res.end(body);
  };
  if (!accounts) return html(503, message('Not available', 'Accounts are not set up on this server.', true));
  const token = new URL(req.url, 'http://x').searchParams.get('token') ?? '';
  if (path === '/auth/verify') {
    try {
      await accounts.verifyEmail({ token });
      return html(200, message('Email confirmed', 'Thanks! Your email is confirmed. You can close this page and go back to Swoopsy.'));
    } catch (err) {
      return html(err.status ? 400 : 500, message('Link not valid', err.status ? err.message : 'Something went wrong. Try again later.', true));
    }
  }
  if (req.method === 'GET') return html(200, resetForm(token));
  if (authLimited(`ip:${clientIp(req)}`)) return html(429, message('Slow down', 'Too many tries. Wait a few minutes.', true));
  const form = new URLSearchParams(await readBody(req, 16 * 1024));
  const t = form.get('token') ?? '';
  if (form.get('password') !== form.get('confirm')) return html(422, resetForm(t, 'The two passwords do not match.'));
  try {
    await accounts.resetPassword({ token: t, password: form.get('password') ?? '' });
    return html(200, message('Password changed', 'Your new password is saved. Open Swoopsy and sign in with it.'));
  } catch (err) {
    if (!err.status) throw err;
    return err.code === 'bad_token'
      ? html(400, message('Link not valid', err.message, true))
      : html(422, resetForm(t, err.message));
  }
}

export function createServer({ db = null, mail, push: pushOptions, previewer, gifsKey, chatKey = process.env.CHAT_ENCRYPTION_KEY, calls: callOptions } = {}) {
  const accounts = db ? new Accounts(db, mail && { mail }) : null;
  const sync = db ? new Sync(db) : null;
  const hub = new Hub();
  const social = db ? new Social(db, hub) : null;
  const sharing = db ? new Sharing(db, hub, social) : null;
  // A malformed key stops the server here, before anything is stored with it.
  const cipher = new Cipher(parseKey(chatKey));
  const chat = db ? new Chat(db, hub, social, sharing, { cipher, ...(previewer && { previewer }) }) : null;
  const push = db ? new Push(db, pushOptions) : null;
  const qr = db ? new QrLogin(db, accounts) : null;
  const gifs = new Gifs(gifsKey);
  if (social) social.push = push;
  const calls = chat ? new Calls(hub, chat, social, callOptions) : null;
  const dbRoutes = db ? accountRoutes(accounts, sync, { social, sharing, chat, push, qr, gifs, calls }) : {};
  // Uploads picked but never sent are cleared out now and then.
  const sweeper = chat && setInterval(() => chat.media.sweep().catch((e) => console.error('media sweep:', e.message)), 60 * 60_000);
  sweeper?.unref?.();

  const server = http.createServer(async (req, res) => {
    try {
      const path = new URL(req.url, 'http://x').pathname;
      // Browsers ask permission first; the web app runs on another origin.
      if (req.method === 'OPTIONS') {
        res.writeHead(204, CORS);
        return res.end();
      }
      if (req.method === 'GET' && path === '/health') return send(res, 200, { ok: true, accounts: !!db });
      if (path === '/auth/verify' && req.method === 'GET') return await emailLinkPage(req, res, path, accounts);
      if (path === '/auth/reset' && (req.method === 'GET' || req.method === 'POST')) {
        return await emailLinkPage(req, res, path, accounts);
      }

      if ((req.method === 'GET' || req.method === 'HEAD') && !path.startsWith('/v1/')) return serveStatic(path, req, res);

      // Live updates: one long-lived response per open app.
      if (req.method === 'GET' && path === '/v1/events') {
        if (!db) return send(res, 503, { error: 'Accounts are not set up on this server yet.', code: 'accounts_off' });
        if (APP_KEY && req.headers['x-app-key'] !== APP_KEY) return send(res, 401, { error: 'unauthorized' });
        const user = await accounts.authenticate(bearer(req));
        if (!user) return send(res, 401, { error: 'Please sign in again.', code: 'signed_out' });
        if (!hub.open(user.id, req, res, CORS)) return send(res, 429, { error: 'Too many open windows', code: 'rate_limited' });
        return;
      }

      // Profile and group photos: open, so <img> tags can show them. The address
      // changes with each new photo, so they can be cached for good.
      const avatar = req.method === 'GET' && /^\/v1\/(avatars|group-photos)\/([0-9a-f-]{36})$/i.exec(path);
      if (avatar) {
        const id = avatar[2].toLowerCase();
        const photo = db && (avatar[1] === 'avatars' ? await accounts.photo(id) : chat ? await chat.groupPhoto(id) : null);
        if (!photo) return send(res, 404, { error: 'not found' });
        res.writeHead(200, {
          ...CORS,
          'content-type': photo.mime,
          'content-length': photo.data.length,
          'cache-control': 'public, max-age=31536000, immutable',
          'x-content-type-options': 'nosniff',
          'content-security-policy': "default-src 'none'",
          'cross-origin-resource-policy': 'cross-origin',
        });
        return res.end(photo.data);
      }

      // Photos and videos in chats. The address is a long random id that only
      // the chat's members get, like a private link; sent files never change.
      const media = (req.method === 'GET' || req.method === 'HEAD') && /^\/v1\/chat\/media\/([0-9a-f-]{36})$/i.exec(path);
      if (media) return await serveMedia(req, res, chat, media[1]);

      // A photo or video for a chat, sent as the file itself (not JSON).
      if (req.method === 'POST' && path === '/v1/chat/upload') {
        if (!db) return send(res, 503, { error: 'Accounts are not set up on this server yet.', code: 'accounts_off' });
        if (APP_KEY && req.headers['x-app-key'] !== APP_KEY) return send(res, 401, { error: 'unauthorized' });
        const user = await accounts.authenticate(bearer(req));
        if (!user) return send(res, 401, { error: 'Please sign in again.', code: 'signed_out' });
        if (socialLimited(user.id) || uploadLimited(user.id)) {
          return send(res, 429, { error: 'Too many uploads. Wait a few minutes and try again.', code: 'rate_limited' });
        }
        const conversationId = new URL(req.url, 'http://x').searchParams.get('conversationId');
        const out = await chat.upload(user, { conversationId }, req, Number(req.headers['content-length']) || 0);
        return send(res, 200, out);
      }

      const key = `${req.method} ${path}`;
      const route = dbRoutes[key];
      const handler = routes[key];
      if (!route && !handler) {
        if (!db && (path.startsWith('/v1/auth/') || path.startsWith('/v1/sync/'))) {
          return send(res, 503, { error: 'Accounts are not set up on this server yet.', code: 'accounts_off' });
        }
        return send(res, 404, { error: 'not found' });
      }
      if (APP_KEY && req.headers['x-app-key'] !== APP_KEY) return send(res, 401, { error: 'unauthorized' });

      if (handler) {
        if (rateLimited(clientIp(req))) return send(res, 429, { error: 'slow down' });
        return send(res, 200, await handler(await readJson(req)));
      }

      const ctx = { req, user: null };
      if (route.poll) {
        if (pollLimited(`ip:${clientIp(req)}`)) return send(res, 429, { error: 'slow down', code: 'rate_limited' });
      } else if (route.open) {
        if (authLimited(`ip:${clientIp(req)}`)) {
          return send(res, 429, { error: 'Too many tries. Wait a few minutes and try again.', code: 'rate_limited' });
        }
      } else {
        ctx.user = await accounts.authenticate(bearer(req));
        if (!ctx.user) return send(res, 401, { error: 'Please sign in again.', code: 'signed_out' });
        if (route.sync && syncLimited(ctx.user.id)) return send(res, 429, { error: 'slow down', code: 'rate_limited' });
        if ((route.social || route.lookup) && socialLimited(ctx.user.id)) return send(res, 429, { error: 'slow down', code: 'rate_limited' });
        if (route.lookup && lookupLimited(ctx.user.id)) {
          return send(res, 429, { error: 'Too many searches. Wait a minute and try again.', code: 'rate_limited' });
        }
      }
      const body = req.method === 'GET' ? {} : await readJson(req, route.big ? 8 * 1024 * 1024 : route.photo ? 1024 * 1024 : 64 * 1024);
      send(res, 200, await route.run(body, ctx));
    } catch (err) {
      if (!err.status) console.error(err);
      if (res.headersSent) return res.end();
      send(res, err.status || 500, { error: err.status ? err.message : 'internal error', ...(err.code && { code: err.code }) });
    }
  });
  server.hub = hub;
  server.chat = chat;
  server.calls = calls;
  return server;
}

/** Sends a chat photo or video, or the part a player asks for (Range). */
async function serveMedia(req, res, chat, id) {
  const info = chat && (await chat.media.info(id));
  if (!info) return send(res, 404, { error: 'not found' });
  const headers = {
    ...CORS,
    'content-type': info.mime,
    'accept-ranges': 'bytes',
    'cache-control': 'private, max-age=31536000, immutable',
    'x-content-type-options': 'nosniff',
    'content-security-policy': "default-src 'none'",
    'cross-origin-resource-policy': 'cross-origin',
    'referrer-policy': 'no-referrer',
  };
  let start = 0;
  let end = info.size - 1;
  let status = 200;
  const range = /^bytes=(\d*)-(\d*)$/.exec(String(req.headers.range ?? '').trim());
  if (range && (range[1] || range[2])) {
    if (range[1]) {
      start = Number(range[1]);
      if (range[2]) end = Math.min(Number(range[2]), info.size - 1);
    } else {
      start = Math.max(0, info.size - Number(range[2]));
    }
    if (start > end || start >= info.size) {
      res.writeHead(416, { ...headers, 'content-range': `bytes */${info.size}` });
      return res.end();
    }
    status = 206;
    headers['content-range'] = `bytes ${start}-${end}/${info.size}`;
  }
  headers['content-length'] = end - start + 1;
  res.writeHead(status, headers);
  if (req.method === 'HEAD' || info.size === 0) return res.end();
  for await (const piece of chat.media.read(info.id, start, end)) {
    if (!res.write(piece)) {
      await new Promise((r) => {
        res.once('drain', r);
        res.once('close', r);
      });
    }
    if (res.destroyed) return;
  }
  res.end();
}

async function main() {
  const db = connect();
  if (db) {
    await db.migrate();
    console.log('  accounts and sync: on (Postgres)');
  } else {
    console.log('  DATABASE_URL not set — accounts and sync disabled');
  }
  const server = createServer({ db });
  server.listen(PORT, () => {
    console.log(`stash backend on :${PORT}`);
    if (server.chat?.cipher.on) {
      console.log('  chat encryption: on');
      // Messages and files from before the key was set get encrypted in the background.
      server.chat
        .encryptExisting()
        .then((r) => (r.messages || r.pieces) && console.log(`  encrypted ${r.messages} older messages and ${r.pieces} file pieces`))
        .catch((e) => console.error('encrypting older messages failed:', e.message));
    } else if (db) {
      console.log('  CHAT_ENCRYPTION_KEY not set — chat messages are stored unencrypted');
    }
    // Compress the big entry files now, not while the first visitor waits.
    for (const f of ['index.html', 'main.dart.js', 'flutter_bootstrap.js', 'sqlite3.wasm']) loadFile(f).catch(() => {});
    if (!process.env.ANTHROPIC_API_KEY) console.log('  ANTHROPIC_API_KEY not set — AI suggestions disabled');
    if (!process.env.META_APP_TOKEN) console.log('  META_APP_TOKEN not set — Instagram uses Open Graph only');
    if (!process.env.FIREBASE_SERVICE_ACCOUNT) console.log('  FIREBASE_SERVICE_ACCOUNT not set — no phone notifications');
    if (!process.env.GIPHY_API_KEY) console.log('  GIPHY_API_KEY not set — no GIF search in chats (GIF files still work)');
  });
  if (!process.env.RESEND_API_KEY && db) console.log('  RESEND_API_KEY not set — account emails are printed to the log');
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main();
