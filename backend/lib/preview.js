// Link previews for chat messages: a title, a short text and a picture for
// the first link in a message, like other chat apps show.
//
// Links to the supported platforms go through fetchMetadata. Any other site
// is fetched here, and only from public addresses: every hop of a redirect is
// checked, and the address a name resolves to is checked at connect time, so
// a message cannot make the server reach its own network.

import http from 'node:http';
import https from 'node:https';
import dns from 'node:dns';
import net from 'node:net';
import { canonicalize } from './urls.js';
import { fetchMetadata, BOT_UA } from './metadata.js';

const TIMEOUT_MS = 4000;
const MAX_BYTES = 512 * 1024;
const MAX_HOPS = 4;
const CACHE_MAX = 500;
const CACHE_TTL_MS = 30 * 60 * 1000;
const cache = new Map(); // url -> { at, value }

const PLATFORM_NAMES = {
  instagram: 'Instagram', tiktok: 'TikTok', youtube: 'YouTube', facebook: 'Facebook', x: 'X', pinterest: 'Pinterest',
};

/** The first web link in a message, or null. */
export function firstLink(text) {
  if (typeof text !== 'string') return null;
  for (const m of text.matchAll(/https?:\/\/[^\s<>"']+/gi)) {
    const raw = m[0].replace(/[).,!?:;]+$/, '');
    try {
      const u = new URL(raw);
      if ((u.protocol === 'https:' || u.protocol === 'http:') && u.hostname.includes('.')) return u.toString();
    } catch {
      // not a link after all
    }
  }
  return null;
}

/** True for loopback, private, link-local, carrier-grade NAT, multicast and other non-public addresses. */
export function isPrivateAddress(ip) {
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split('.').map(Number);
    return (
      a === 0 || a === 10 || a === 127 || a >= 224 ||
      (a === 100 && b >= 64 && b <= 127) ||
      (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) ||
      (a === 192 && b === 0) ||
      (a === 198 && (b === 18 || b === 19))
    );
  }
  if (net.isIPv6(ip)) {
    const v = ip.toLowerCase();
    const mapped = v.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/)?.[1];
    if (mapped) return isPrivateAddress(mapped);
    return (
      v === '::' || v === '::1' || v.startsWith('fc') || v.startsWith('fd') || v.startsWith('fe8') ||
      v.startsWith('fe9') || v.startsWith('fea') || v.startsWith('feb') || v.startsWith('ff') ||
      v.startsWith('64:ff9b:') || v.startsWith('2001:db8:') || v.startsWith('::ffff:')
    );
  }
  return true;
}

/** dns.lookup that refuses names pointing at non-public addresses. */
function publicLookup(hostname, options, callback) {
  dns.lookup(hostname, { all: true, family: options?.family ?? 0 }, (err, addresses) => {
    if (err) return callback(err);
    if (!addresses.length || addresses.some((a) => isPrivateAddress(a.address))) {
      return callback(Object.assign(new Error('blocked address'), { code: 'EBLOCKED' }));
    }
    if (options?.all) return callback(null, addresses);
    return callback(null, addresses[0].address, addresses[0].family);
  });
}

/** One GET, without following redirects. Resolves { status, location, type, body }. */
function getOnce(url) {
  return new Promise((resolve, reject) => {
    const u = new URL(url);
    if (u.protocol !== 'https:' && u.protocol !== 'http:') return reject(new Error('bad scheme'));
    if (u.port && u.port !== '80' && u.port !== '443') return reject(new Error('bad port'));
    if (u.username || u.password) return reject(new Error('credentials in link'));
    const host = u.hostname.replace(/^\[|\]$/g, '');
    // Addresses written as numbers never reach the lookup: check them here.
    if (net.isIP(host) && isPrivateAddress(host)) return reject(new Error('blocked address'));
    if (host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.internal') || host.endsWith('.local')) {
      return reject(new Error('blocked address'));
    }
    const lib = u.protocol === 'https:' ? https : http;
    const req = lib.get(
      u,
      {
        lookup: publicLookup,
        timeout: TIMEOUT_MS,
        headers: { 'user-agent': BOT_UA, accept: 'text/html,application/xhtml+xml', 'accept-language': 'en' },
      },
      (res) => {
        const status = res.statusCode ?? 0;
        const type = String(res.headers['content-type'] ?? '');
        if (status >= 300 && status < 400) {
          res.resume();
          return resolve({ status, location: res.headers.location ?? null, type, body: '' });
        }
        if (status !== 200 || !/text\/html|application\/xhtml/i.test(type)) {
          res.resume();
          return resolve({ status, location: null, type, body: '' });
        }
        let size = 0;
        const chunks = [];
        res.on('data', (c) => {
          size += c.length;
          chunks.push(c);
          // Everything a preview needs sits in <head>.
          if (size >= MAX_BYTES) res.destroy();
        });
        const done = () => resolve({ status, location: null, type, body: Buffer.concat(chunks).toString('utf8') });
        res.on('end', done);
        res.on('close', done);
        res.on('error', reject);
      },
    );
    req.on('timeout', () => req.destroy(new Error('timeout')));
    req.on('error', reject);
    setTimeout(() => req.destroy(new Error('timeout')), TIMEOUT_MS + 500).unref();
  });
}

/** A public web page's HTML, following up to MAX_HOPS redirects. */
export async function fetchPublicHtml(url) {
  let current = url;
  for (let hop = 0; hop <= MAX_HOPS; hop++) {
    const res = await getOnce(current);
    if (res.location) {
      current = new URL(res.location, current).toString();
      continue;
    }
    return res.body ? { url: current, html: res.body } : null;
  }
  return null;
}

function decode(s) {
  return s
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/&quot;/g, '"')
    .replace(/&apos;|&#39;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&');
}

function meta(html, names) {
  for (const name of names) {
    const tag = html.match(new RegExp(`<meta[^>]+(?:property|name)\\s*=\\s*["']${name}["'][^>]*>`, 'i'))?.[0];
    const content = tag?.match(/content\s*=\s*"([^"]*)"/i)?.[1] ?? tag?.match(/content\s*=\s*'([^']*)'/i)?.[1];
    if (content?.trim()) return decode(content).trim();
  }
  return null;
}

const clip = (s, n) => (s && s.length > n ? `${s.slice(0, n - 1).trimEnd()}…` : s || null);

/** Title, text and picture from a page's Open Graph / Twitter tags, or its <title>. */
export function parsePage(html, pageUrl) {
  const head = html.slice(0, MAX_BYTES);
  const title = meta(head, ['og:title', 'twitter:title']) ?? decode(head.match(/<title[^>]*>([^<]*)<\/title>/i)?.[1] ?? '').trim();
  const description = meta(head, ['og:description', 'twitter:description', 'description']);
  let image = meta(head, ['og:image:secure_url', 'og:image', 'twitter:image', 'twitter:image:src']);
  try {
    image = image ? new URL(image, pageUrl).toString() : null;
  } catch {
    image = null;
  }
  // Only https pictures: the apps and the website will not load others.
  if (image && !image.startsWith('https://')) image = null;
  const host = new URL(pageUrl).hostname.replace(/^www\./, '');
  return {
    url: pageUrl,
    site: clip(meta(head, ['og:site_name']), 60) ?? host,
    title: clip(title, 200),
    description: clip(description, 300),
    image: image && image.length <= 2000 ? image : null,
    platform: null,
    author: null,
  };
}

/** Preview of a link to one of the supported platforms. */
async function platformPreview(url) {
  const m = await fetchMetadata(url);
  if (!m?.ok) return null;
  return {
    url: m.url,
    site: PLATFORM_NAMES[m.platform] ?? m.platform,
    title: m.authorName || (m.author ? `@${m.author}` : null),
    description: clip(m.caption, 300),
    image: m.thumbnailUrl,
    platform: m.platform,
    author: m.author,
    photos: m.media?.length || 0,
  };
}

/** A preview for `url`, or null when there is nothing worth showing. Never throws. */
export async function linkPreview(url) {
  const hit = cache.get(url);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.value;
  let value = null;
  try {
    if (canonicalize(url)) {
      value = await platformPreview(url);
    } else {
      const page = await fetchPublicHtml(url);
      if (page) {
        const p = parsePage(page.html, page.url);
        value = p.title || p.description || p.image ? p : null;
      }
    }
  } catch {
    value = null;
  }
  if (cache.size >= CACHE_MAX) cache.delete(cache.keys().next().value);
  cache.set(url, { at: Date.now(), value });
  return value;
}
