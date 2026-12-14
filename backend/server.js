import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { extractUrl, resolve } from './lib/urls.js';
import { fetchMetadata } from './lib/metadata.js';
import { suggestFolder } from './lib/suggest.js';
import { extractDetails, searchPosts, tidyLibrary } from './lib/assist.js';

const PORT = Number(process.env.PORT || 8787);
const APP_KEY = process.env.APP_KEY || '';
const RATE_LIMIT = 60; // requests per minute per IP
const hits = new Map();

function rateLimited(ip) {
  const now = Date.now();
  const h = hits.get(ip);
  if (!h || now - h.start > 60_000) {
    hits.set(ip, { start: now, n: 1 });
    return false;
  }
  return ++h.n > RATE_LIMIT;
}
setInterval(() => {
  const cutoff = Date.now() - 60_000;
  for (const [ip, h] of hits) if (h.start < cutoff) hits.delete(ip);
}, 60_000).unref();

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
  'access-control-allow-headers': 'content-type, x-app-key',
  'access-control-max-age': '86400',
};

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', ...CORS });
  res.end(JSON.stringify(body));
}

async function readJson(req) {
  const chunks = [];
  let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > 256 * 1024) throw Object.assign(new Error('body too large'), { status: 413 });
    chunks.push(c);
  }
  try {
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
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

async function serveStatic(path, res) {
  let rel;
  try {
    rel = decodeURIComponent(path).replace(/^\/+/, '');
  } catch {
    return send(res, 400, { error: 'bad path' });
  }
  if (rel.split(/[\\/]/).includes('..')) return send(res, 400, { error: 'bad path' });
  // A path with no file extension is a page inside the app: answer with the app itself.
  const file = rel === '' || !extname(rel) ? 'index.html' : rel;
  try {
    const body = await readFile(join(PUBLIC, file));
    // The entry files change on every release; everything else can be cached for a day.
    const fresh = file === 'index.html' || /^(flutter_bootstrap|flutter_service_worker|main\.dart|version)\b/.test(file);
    res.writeHead(200, {
      'content-type': TYPES[extname(file)] ?? 'application/octet-stream',
      'cache-control': fresh ? 'no-cache' : 'public, max-age=86400',
    });
    res.end(body);
  } catch {
    send(res, 404, { error: 'not found' });
  }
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

const server = http.createServer(async (req, res) => {
  try {
    const path = new URL(req.url, 'http://x').pathname;
    // Browsers ask permission first; the web app runs on another origin.
    if (req.method === 'OPTIONS') {
      res.writeHead(204, CORS);
      return res.end();
    }
    if (req.method === 'GET' && path === '/health') return send(res, 200, { ok: true });

    if (req.method === 'GET' && !path.startsWith('/v1/')) return serveStatic(path, res);

    const handler = routes[`${req.method} ${path}`];
    if (!handler) return send(res, 404, { error: 'not found' });
    if (APP_KEY && req.headers['x-app-key'] !== APP_KEY) return send(res, 401, { error: 'unauthorized' });
    if (rateLimited(clientIp(req))) return send(res, 429, { error: 'slow down' });

    send(res, 200, await handler(await readJson(req)));
  } catch (err) {
    if (!err.status) console.error(err);
    send(res, err.status || 500, { error: err.status ? err.message : 'internal error' });
  }
});

server.listen(PORT, () => {
  console.log(`stash backend on :${PORT}`);
  if (!process.env.ANTHROPIC_API_KEY) console.log('  ANTHROPIC_API_KEY not set — AI suggestions disabled');
  if (!process.env.META_APP_TOKEN) console.log('  META_APP_TOKEN not set — Instagram uses Open Graph only');
});
