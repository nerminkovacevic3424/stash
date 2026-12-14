import { resolve, youtubeId } from './urls.js';

const TIMEOUT_MS = 4000;
const CACHE_TTL_MS = 60 * 60 * 1000;
const CACHE_MAX = 2000;
const cache = new Map(); // url -> { at, value }
/** At most this many photos are kept for one post (a carousel, or the pins of a board). */
export const MAX_MEDIA = 50;

// Identify honestly as a link-preview bot. Sites that refuse bots simply yield no
// preview, and the app saves the bare URL instead.
export const BOT_UA = 'StashLinkPreview/1.0 (link preview fetcher)';

async function getJson(url) {
  const res = await fetch(url, { signal: AbortSignal.timeout(TIMEOUT_MS), headers: { accept: 'application/json' } });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

function decodeEntities(s) {
  return s
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&');
}

function metaTag(html, property) {
  const tag = html.match(new RegExp(`<meta[^>]+(?:property|name)=["']${property}["'][^>]*>`, 'i'))?.[0];
  const content = tag?.match(/content=["']([^"']*)["']/i)?.[1] ?? tag?.match(/content="([^"]*)"/i)?.[1];
  return content ? decodeEntities(content).trim() : null;
}

export function hashtagsOf(text) {
  if (!text) return [];
  return [...new Set([...text.matchAll(/#([\p{L}\p{N}_]+)/gu)].map((m) => m[1].toLowerCase()))].slice(0, 30);
}

async function tiktok(url) {
  const d = await getJson(`https://www.tiktok.com/oembed?url=${encodeURIComponent(url)}`);
  const fromUrl = d.author_url?.match(/@([^/?]+)/)?.[1];
  return {
    author: (d.author_unique_id || fromUrl || '').toLowerCase() || null,
    authorName: d.author_name || null,
    caption: d.title || null,
    thumbnailUrl: d.thumbnail_url || null,
  };
}

async function youtube(url) {
  const id = youtubeId(new URL(url));
  // Every video has a cover at a fixed address, even when oEmbed is refused.
  const cover = id ? `https://i.ytimg.com/vi/${id}/hqdefault.jpg` : null;
  const d = await getJson(`https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(url)}`).catch(() => ({}));
  const handle = d.author_url?.match(/youtube\.com\/@([^/?]+)/)?.[1];
  return {
    author: (handle || d.author_name || '').toLowerCase() || null,
    authorName: d.author_name || null,
    caption: d.title || null,
    thumbnailUrl: d.thumbnail_url || cover,
  };
}

async function instagramOembed(url) {
  const token = process.env.META_APP_TOKEN;
  if (!token) return {};
  const d = await getJson(
    `https://graph.facebook.com/v22.0/instagram_oembed?url=${encodeURIComponent(url)}&access_token=${encodeURIComponent(token)}`,
  );
  // Newer "Meta oEmbed Read" responses omit author/thumbnail; the embed html
  // still carries the caption and handle, so mine it as well.
  const html = typeof d.html === 'string' ? d.html : '';
  const handle = html.match(/instagram\.com\/([A-Za-z0-9._]+)\/?\?utm_source=ig_embed/)?.[1];
  return {
    author: (d.author_name || handle || '').toLowerCase() || null,
    authorName: d.author_name || null,
    caption: d.title || null,
    thumbnailUrl: d.thumbnail_url || null,
  };
}

async function openGraph(url, platform) {
  const res = await fetch(url, {
    signal: AbortSignal.timeout(TIMEOUT_MS),
    redirect: 'manual', // a redirect here means a login wall
    headers: { 'user-agent': BOT_UA, accept: 'text/html' },
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const html = (await res.text()).slice(0, 400_000);
  const title = metaTag(html, 'og:title');
  const desc = metaTag(html, 'og:description');
  const thumbnailUrl = metaTag(html, 'og:image');
  if (platform !== 'instagram') return { author: null, authorName: null, caption: desc || title, thumbnailUrl };
  // og:title:        Display Name on Instagram: "caption…"
  // og:description:  12K likes, 340 comments - handle on March 3, 2025: "caption…"
  // og:url:          https://www.instagram.com/handle/reel/CODE/
  const handle = metaTag(html, 'og:url')?.match(/instagram\.com\/([A-Za-z0-9._]+)\/(?:p|reel|tv)\//)?.[1];
  const t = title?.match(/^(.*?) on Instagram:\s*["“]?([\s\S]*?)["”]?$/);
  const d = desc?.match(/-\s*([A-Za-z0-9._]+) on [^:]+:\s*["“]?([\s\S]*?)["”]?\.?$/);
  return {
    author: (handle || d?.[1])?.toLowerCase() || null,
    authorName: t?.[1] || null,
    caption: t?.[2] || d?.[2] || desc || title || null,
    thumbnailUrl,
  };
}

async function getHtml(url) {
  const res = await fetch(url, {
    signal: AbortSignal.timeout(TIMEOUT_MS),
    redirect: 'manual',
    headers: { 'user-agent': BOT_UA, accept: 'text/html' },
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.text();
}

const stripTags = (html) => decodeEntities(html.replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, '')).trim();

/**
 * Instagram's public embed page (the one an <iframe> embed loads). It carries
 * the cover image, handle and caption even when the post page itself does not.
 */
export function parseInstagramEmbed(html) {
  const img = html.match(/<img[^>]+class="EmbeddedMediaImage"[^>]*>/)?.[0]?.match(/src="([^"]+)"/)?.[1];
  const handle =
    html.match(/class="UsernameText"[^>]*>([^<]+)</)?.[1] ?? html.match(/class="CaptionUsername"[^>]*>([^<]+)</)?.[1];
  const block = html.match(/<div class="Caption">([\s\S]*?)<div class="CaptionComments"/)?.[1]
    ?? html.match(/<div class="Caption">([\s\S]*?)<\/div>/)?.[1];
  // The caption block opens with the author's handle as a link; drop it.
  const caption = block ? stripTags(block.replace(/<a class="CaptionUsername"[\s\S]*?<\/a>/, '')) : null;
  const cover = img ? decodeEntities(img) : null;
  const media = instagramSidecar(html);
  return {
    author: handle?.trim().toLowerCase() || null,
    authorName: null,
    caption: caption || null,
    thumbnailUrl: cover || media[0] || null,
    media,
  };
}

/**
 * The photos of a carousel post. For those the embed page sets isSidecar and
 * carries the post as JSON (a string inside contextJSON) with one entry per slide.
 */
export function instagramSidecar(html) {
  if (!/"isSidecar":true/.test(html)) return [];
  const raw = html.match(/"contextJSON":("(?:[^"\\]|\\.)*")/)?.[1];
  if (!raw) return [];
  let ctx;
  try {
    ctx = JSON.parse(JSON.parse(raw));
  } catch {
    return [];
  }
  const post = ctx?.gql_data?.shortcode_media ?? ctx?.context?.media ?? ctx?.shortcode_media;
  const edges = post?.edge_sidecar_to_children?.edges ?? [];
  const urls = edges.map((e) => e?.node?.display_url || e?.node?.display_resources?.at?.(-1)?.src).filter(Boolean);
  return cleanMedia(urls);
}

/** Up to MAX_MEDIA distinct https image addresses. */
export function cleanMedia(urls) {
  const out = [];
  for (const u of urls) {
    if (typeof u !== 'string' || !/^https:\/\//.test(u) || u.length > 2000 || out.includes(u)) continue;
    out.push(u);
    if (out.length >= MAX_MEDIA) break;
  }
  return out;
}

/** TikTok ships the post's details as JSON inside the public page. */
export function parseTikTokPage(html) {
  const json = html.match(/<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>([\s\S]*?)<\/script>/)?.[1];
  if (!json) return {};
  let item;
  try {
    item = JSON.parse(json).__DEFAULT_SCOPE__?.['webapp.video-detail']?.itemInfo?.itemStruct;
  } catch {
    return {};
  }
  if (!item) return {};
  // Photo posts ("/photo/…") list their slides here.
  const media = cleanMedia((item.imagePost?.images ?? []).map((i) => i?.imageURL?.urlList?.[0]));
  return {
    author: item.author?.uniqueId?.toLowerCase() || null,
    authorName: item.author?.nickname || null,
    caption: item.desc || null,
    thumbnailUrl: item.video?.cover || item.video?.originCover || media[0] || null,
    media,
  };
}

/** The biggest picture Pinterest lists for a pin (its CDN also serves 736x for every pin). */
function pinImage(images) {
  if (!images || typeof images !== 'object') return null;
  if (images.orig?.url) return images.orig.url;
  const best = Object.values(images).filter((i) => i?.url).sort((a, b) => (b.width ?? 0) - (a.width ?? 0))[0]?.url;
  return best ? best.replace(/\/(?:236x|237x|474x|564x)\//, '/736x/') : null;
}

/** The slides of an idea pin, or just its picture. */
function pinSlides(p) {
  const pages = p.story_pin_data?.pages ?? [];
  const slides = pages.length > 1
    ? pages.map((page) => {
        for (const b of page?.blocks ?? []) {
          const img = pinImage(b?.image?.images) || b?.video_data?.video_list?.V_720P?.thumbnail || null;
          if (img) return img;
        }
        return null;
      })
    : [];
  return cleanMedia([...slides, pinImage(p.images)]);
}

/** A pin, or a whole board, through the JSON that Pinterest's own embed widgets use. */
export async function pinterest(url) {
  const seg = new URL(url).pathname.split('/').filter(Boolean);
  if (seg[0] === 'pin' && /^\d+$/.test(seg[1] ?? '')) {
    const p = (await getJson(`https://widgets.pinterest.com/v3/pidgets/pins/info/?pin_ids=${seg[1]}`)).data?.[0];
    if (!p) return {};
    return pinMeta(p);
  }
  if (seg.length === 2) {
    const d = (await getJson(`https://widgets.pinterest.com/v3/pidgets/boards/${encodeURIComponent(seg[0])}/${encodeURIComponent(seg[1])}/pins/`)).data;
    if (!d?.board) return {};
    return boardMeta(d);
  }
  return {};
}

export function pinMeta(p) {
  const title = decodeEntities(p.story_pin_data?.metadata?.pin_title || p.title || p.grid_title || '').trim();
  const desc = decodeEntities(p.description || '').trim();
  const media = pinSlides(p);
  const handle = p.native_creator?.username || p.pinner?.profile_url?.match(/pinterest\.com\/([^/]+)/)?.[1] || p.pinner?.username;
  return {
    author: handle?.toLowerCase() || null,
    authorName: decodeEntities(p.native_creator?.full_name || p.pinner?.full_name || '') || null,
    caption: [title, desc].filter((t, i, a) => t && a.indexOf(t) === i).join('\n\n') || null,
    thumbnailUrl: media[0] || null,
    media,
  };
}

export function boardMeta(d) {
  const media = cleanMedia((d.pins ?? []).map((p) => pinImage(p.images)));
  const name = decodeEntities(d.board.name || '').trim();
  const desc = decodeEntities(d.board.description || '').trim();
  const handle = d.user?.profile_url?.match(/pinterest\.com\/([^/]+)/)?.[1] || d.board.url?.split('/').filter(Boolean)[0];
  return {
    author: handle?.toLowerCase() || null,
    authorName: decodeEntities(d.user?.full_name || '') || null,
    caption: [name && `${name} (board)`, desc].filter(Boolean).join('\n\n') || null,
    thumbnailUrl: media[0] || d.board.image_thumbnail_url || null,
    media,
  };
}

const BOILERPLATE = new Set([
  'facebook', 'instagram', 'tiktok', 'tiktok - make your day', 'youtube', 'x', 'log in or sign up to view',
  'log into facebook',
]);

const merge = (a, b) => ({
  ...Object.fromEntries(['author', 'authorName', 'caption', 'thumbnailUrl'].map((k) => [k, a[k] || b[k] || null])),
  media: a.media?.length ? a.media : b.media ?? [],
});

/** Resolves short links, then fetches preview metadata. Never throws. */
export async function fetchMetadata(rawUrl) {
  const link = await resolve(rawUrl);
  if (!link) return null;

  const hit = cache.get(link.url);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.value;

  let meta = {};
  try {
    const first = { tiktok, instagram: instagramOembed, youtube, pinterest }[link.platform];
    meta = first ? await first(link.url).catch(() => ({})) : {};
    if (!meta.caption || !meta.thumbnailUrl) {
      meta = merge(meta, await openGraph(link.url, link.platform).catch(() => ({})));
    }
    // Carousels and photo posts: only the embed page (Instagram) or the post page (TikTok) lists every photo.
    const path = new URL(link.url).pathname;
    const slides = (link.platform === 'instagram' && path.startsWith('/p/')) || (link.platform === 'tiktok' && path.includes('/photo/'));
    if (!meta.caption || !meta.thumbnailUrl || slides) {
      const more =
        link.platform === 'tiktok'
          ? getHtml(link.url).then(parseTikTokPage)
          : link.platform === 'instagram'
            ? getHtml(`${link.url}embed/captioned/`).then(parseInstagramEmbed)
            : null;
      if (more) meta = merge(meta, await more.catch(() => ({})));
    }
  } catch {
    meta = {};
  }

  if (BOILERPLATE.has(String(meta.caption ?? '').toLowerCase())) meta.caption = null;

  const value = {
    url: link.url,
    platform: link.platform,
    resolved: !link.needsResolve,
    author: meta.author || link.author || null,
    authorName: meta.authorName || null,
    caption: meta.caption || null,
    thumbnailUrl: meta.thumbnailUrl || null,
    // Every photo of a carousel, photo post or board; empty for a single video or photo.
    media: (meta.media?.length ?? 0) > 1 ? meta.media : [],
    hashtags: hashtagsOf(meta.caption),
    ok: Boolean(meta.caption || meta.thumbnailUrl || meta.author),
  };
  if (value.ok) {
    if (cache.size >= CACHE_MAX) cache.delete(cache.keys().next().value);
    cache.set(link.url, { at: Date.now(), value });
  }
  return value;
}
