import { fail } from './accounts.js';

/** Bytes per stored piece. Ranges are served by reading only the pieces they cover. */
export const CHUNK = 512 * 1024;
export const MAX_IMAGE = 15 * 1024 * 1024;
export const MAX_VIDEO = 100 * 1024 * 1024;
/** Uploads not sent in a message within this time are removed. */
const UNSENT_TTL = '1 day';

/**
 * What a file is, from its first bytes. Only formats every browser and both
 * phone apps can show. iPhone .mov files are served as MP4, which is what
 * lets Chrome and Android play them.
 */
export function sniff(head) {
  const b = head;
  if (b.length < 12) return null;
  if (b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return 'image/jpeg';
  if (b[0] === 0x89 && b.toString('latin1', 1, 4) === 'PNG') return 'image/png';
  if (b.toString('latin1', 0, 4) === 'GIF8') return 'image/gif';
  if (b.toString('latin1', 0, 4) === 'RIFF' && b.toString('latin1', 8, 12) === 'WEBP') return 'image/webp';
  if (b.toString('latin1', 4, 8) === 'ftyp') {
    const brand = b.toString('latin1', 8, 12);
    if (/^(heic|heix|hevc|heim|heis|mif1|msf1|avif)/.test(brand)) return 'heic';
    return 'video/mp4';
  }
  if (b[0] === 0x1a && b[1] === 0x45 && b[2] === 0xdf && b[3] === 0xa3) return 'video/webm';
  return null;
}

export const mediaKind = (mime) => (mime === 'image/gif' ? 'gif' : mime.startsWith('video/') ? 'video' : 'image');
export const mediaPath = (id) => `/v1/chat/media/${id}`;

/** Photos, videos and GIF files for chats, kept in the database in pieces. */
export class ChatMedia {
  constructor(db, cipher) {
    this.cipher = cipher;
    this.db = db;
  }

  /**
   * Stores an upload as it streams in. `stream` yields Buffers. The type is
   * read from the first bytes; the size limit depends on it.
   */
  async upload(user, conversationId, stream, declaredLength) {
    if (declaredLength > MAX_VIDEO) throw fail(413, 'That file is too big. Videos can be up to 100 MB.', 'too_big');
    let id = null;
    let mime = null;
    let limit = MAX_VIDEO;
    let size = 0;
    let n = 0;
    let pending = [];
    let pendingSize = 0;
    const flush = async (all) => {
      while (pendingSize >= CHUNK || (all && pendingSize > 0)) {
        const buf = Buffer.concat(pending, pendingSize);
        const piece = buf.subarray(0, Math.min(CHUNK, buf.length));
        const rest = buf.subarray(piece.length);
        // Each piece is encrypted on its own, so a part of a video can be read without the rest.
        await this.db.query(`insert into chat_media_chunks (media_id, n, data, enc) values ($1, $2, $3, $4)`, [
          id,
          n,
          this.cipher.bytes(piece, `${id}:${n}`),
          this.cipher.on,
        ]);
        n++;
        pending = rest.length ? [Buffer.from(rest)] : [];
        pendingSize = rest.length;
      }
    };
    try {
      for await (const c of stream) {
        if (!mime) {
          pending.push(c);
          pendingSize += c.length;
          size += c.length;
          if (pendingSize < 12) continue;
          mime = sniff(Buffer.concat(pending, pendingSize));
          if (mime === 'heic') throw fail(415, 'HEIC photos are not supported yet. Share it as a JPEG.', 'bad_type');
          if (!mime) throw fail(415, 'Send a photo (JPEG, PNG, WebP), a GIF or a video (MP4, MOV, WebM)', 'bad_type');
          limit = mime.startsWith('video/') ? MAX_VIDEO : MAX_IMAGE;
          if (declaredLength > limit) throw fail(413, 'That picture is too big. Photos and GIFs can be up to 15 MB.', 'too_big');
          ({ rows: [{ id }] } = await this.db.query(
            `insert into chat_media (conversation_id, uploader_id, mime) values ($1, $2, $3) returning id`,
            [conversationId, user.id, mime],
          ));
        } else {
          pending.push(c);
          pendingSize += c.length;
          size += c.length;
        }
        if (size > limit) {
          throw fail(413, mime.startsWith('video/') ? 'That video is too big. Videos can be up to 100 MB.' : 'That picture is too big. Photos and GIFs can be up to 15 MB.', 'too_big');
        }
        await flush(false);
      }
      if (!mime) throw fail(422, 'That file is empty', 'empty');
      await flush(true);
      await this.db.query(`update chat_media set size = $2, complete = true where id = $1`, [id, size]);
      return { id, mime, kind: mediaKind(mime), size, url: mediaPath(id) };
    } catch (err) {
      if (id) await this.db.query(`delete from chat_media where id = $1`, [id]).catch(() => {});
      throw err;
    }
  }

  /** A sent file's type and size, or null. Unsent and deleted files are not served. */
  async info(id) {
    if (!/^[0-9a-f-]{36}$/i.test(id)) return null;
    const { rows } = await this.db.query(
      `select cm.id, cm.mime, cm.size from chat_media cm join messages m on m.id = cm.message_id
       where cm.id = $1 and cm.complete and m.deleted_at is null`,
      [id.toLowerCase()],
    );
    return rows[0] ? { ...rows[0], size: Number(rows[0].size) } : null;
  }

  /** Yields the bytes from `start` to `end` (inclusive), a few pieces per query. */
  async *read(id, start, end) {
    const first = Math.floor(start / CHUNK);
    const last = Math.floor(end / CHUNK);
    for (let from = first; from <= last; from += 8) {
      const to = Math.min(last, from + 7);
      const { rows } = await this.db.query(
        `select n, data, enc from chat_media_chunks where media_id = $1 and n between $2 and $3 order by n`,
        [id, from, to],
      );
      for (const r of rows) {
        const data = r.enc ? this.cipher.openBytes(r.data, `${id}:${r.n}`) : r.data;
        const offset = r.n * CHUNK;
        const a = Math.max(0, start - offset);
        const b = Math.min(data.length, end - offset + 1);
        if (b > a) yield data.subarray(a, b);
      }
    }
  }

  /** Encrypts file pieces stored before the key was set. Returns how many. */
  async encryptExisting({ batch = 16 } = {}) {
    if (!this.cipher.on) return 0;
    let done = 0;
    for (;;) {
      const { rows } = await this.db.query(`select media_id, n, data from chat_media_chunks where not enc limit $1`, [batch]);
      if (!rows.length) return done;
      for (const r of rows) {
        await this.db.query(`update chat_media_chunks set data = $3, enc = true where media_id = $1 and n = $2 and not enc`, [
          r.media_id,
          r.n,
          this.cipher.bytes(r.data, `${r.media_id}:${r.n}`),
        ]);
        done++;
      }
    }
  }

  /**
   * Checks the files picked for a message and returns what the message
   * stores for each. They must be your own finished uploads to this chat,
   * not sent yet.
   */
  async claim(client, user, conversationId, items) {
    if (!Array.isArray(items) || !items.length) throw fail(422, 'Pick a photo or video first', 'bad_attachment');
    if (items.length > 10) throw fail(422, 'Send up to 10 photos or videos at once', 'too_many');
    const num = (v, max) => {
      const x = Math.round(Number(v));
      return Number.isFinite(x) && x > 0 ? Math.min(x, max) : null;
    };
    const ids = [];
    const out = [];
    for (const it of items) {
      if (it?.source === 'giphy') {
        const url = giphyUrl(it.url);
        if (!url) throw fail(422, 'That GIF cannot be sent', 'bad_attachment');
        out.push({ kind: 'gif', source: 'giphy', url, width: num(it.width, 4000), height: num(it.height, 4000), title: String(it.title ?? '').slice(0, 140) || null });
        continue;
      }
      const id = String(it?.id ?? '').toLowerCase();
      const poster = it?.poster ? String(it.poster).toLowerCase() : null;
      ids.push(id);
      if (poster) ids.push(poster);
      out.push({ id, poster, width: num(it.width, 20000), height: num(it.height, 20000), duration: num(it.duration, 24 * 3600) });
    }
    if (!ids.length) return { items: out, ids };
    if (ids.some((i) => !/^[0-9a-f-]{36}$/.test(i)) || new Set(ids).size !== ids.length) throw fail(422, 'Upload the files first', 'bad_attachment');
    const { rows } = await client.query(
      `select id, mime from chat_media where id = any($1) and conversation_id = $2 and uploader_id = $3
       and complete and message_id is null for update`,
      [ids, conversationId, user.id],
    );
    const found = new Map(rows.map((r) => [r.id, r.mime]));
    if (found.size !== ids.length) throw fail(422, 'Some files did not finish uploading. Try again.', 'bad_attachment');
    for (const o of out) {
      if (!o.id) continue;
      const mime = found.get(o.id);
      o.kind = mediaKind(mime);
      o.mime = mime;
      o.url = mediaPath(o.id);
      if (o.poster) {
        if (!found.get(o.poster).startsWith('image/')) throw fail(422, 'A video cover must be a picture', 'bad_attachment');
        o.poster = mediaPath(o.poster);
      }
      if (o.kind !== 'video') {
        delete o.duration;
        delete o.poster;
      }
    }
    return { items: out, ids };
  }

  /** Ties claimed files to their message, so they are served and kept. */
  async attach(client, ids, messageId) {
    if (ids.length) await client.query(`update chat_media set message_id = $2 where id = any($1)`, [ids, messageId]);
  }

  /** Removes uploads that were never sent. */
  async sweep() {
    await this.db.query(`delete from chat_media where message_id is null and created_at < now() - interval '${UNSENT_TTL}'`);
  }
}

/** A GIPHY media address, or null for anything else. */
export function giphyUrl(v) {
  let u;
  try {
    u = new URL(String(v ?? ''));
  } catch {
    return null;
  }
  if (u.protocol !== 'https:' || !/^(media\d*|i)\.giphy\.com$/.test(u.hostname)) return null;
  return u.href.slice(0, 1000);
}

/**
 * GIF search through GIPHY, if GIPHY_API_KEY is set. Answers are kept for a
 * few minutes: the free key allows only so many calls an hour.
 */
export class Gifs {
  constructor(key = process.env.GIPHY_API_KEY, fetcher = fetch) {
    this.key = key || '';
    this.fetch = fetcher;
    this.cache = new Map();
  }

  get enabled() {
    return !!this.key;
  }

  async search(query) {
    if (!this.key) return { enabled: false, gifs: [] };
    const q = String(query ?? '').trim().slice(0, 50).toLowerCase();
    const hit = this.cache.get(q);
    if (hit && hit.at > Date.now() - 10 * 60_000) return { enabled: true, gifs: hit.gifs };
    const params = new URLSearchParams({ api_key: this.key, limit: '30', rating: 'pg-13', bundle: 'messaging_non_clips' });
    if (q) params.set('q', q);
    const res = await this.fetch(`https://api.giphy.com/v1/gifs/${q ? 'search' : 'trending'}?${params}`, {
      signal: AbortSignal.timeout(8000),
    }).catch(() => null);
    if (!res?.ok) throw fail(502, 'GIF search is not working right now', 'gifs_down');
    const json = await res.json();
    const gifs = [];
    for (const g of json?.data ?? []) {
      const img = g?.images?.fixed_width;
      const url = giphyUrl(img?.url);
      if (!url) continue;
      gifs.push({ id: String(g.id), title: String(g.title ?? '').slice(0, 140), url, width: Number(img.width) || null, height: Number(img.height) || null });
    }
    if (this.cache.size > 500) this.cache.clear();
    this.cache.set(q, { at: Date.now(), gifs });
    return { enabled: true, gifs };
  }
}
