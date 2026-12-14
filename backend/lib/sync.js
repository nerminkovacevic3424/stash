import { fail } from './accounts.js';

/** Columns a device may send, with how each is checked. */
const TEXT = (max) => (v) => (v == null ? null : String(v).slice(0, max));
const REQ = (max) => (v) => {
  if (v == null || v === '') throw fail(422, 'missing field');
  return String(v).slice(0, max);
};
const INT = (v) => {
  const n = Number(v ?? 0);
  if (!Number.isFinite(n)) throw fail(422, 'bad number');
  return Math.trunc(n);
};
const BOOL = (v) => v === true || v === 1 || v === '1';
/** A JSON list of https addresses, as text. */
export const MEDIA = (v) => {
  if (v == null || v === '') return null;
  let list;
  try {
    list = typeof v === 'string' ? JSON.parse(v) : v;
  } catch {
    throw fail(422, 'bad media');
  }
  if (!Array.isArray(list)) throw fail(422, 'bad media');
  const clean = list.filter((u) => typeof u === 'string' && /^https:\/\//.test(u) && u.length <= 2000).slice(0, 50);
  return JSON.stringify(clean);
};

const TABLES = {
  folders: {
    id: REQ(64), name: REQ(200), emoji: (v) => (v == null ? '📁' : String(v).slice(0, 32)), color: INT,
    sort_order: INT, created_at: INT, updated_at: INT, deleted: BOOL,
  },
  posts: {
    id: REQ(64), url: REQ(4000), source_url: REQ(4000), platform: REQ(32), author: TEXT(200), author_name: TEXT(400),
    caption: TEXT(20000), thumbnail_url: TEXT(4000), note: TEXT(10000), ai_description: TEXT(2000), favorite: INT,
    watched: INT, tags: TEXT(2000), ai_points: TEXT(20000), ai_place: TEXT(400), folder_id: REQ(64),
    created_at: INT, updated_at: INT, deleted: BOOL, media: MEDIA,
  },
};

/** Columns older apps do not know: a row they send without one keeps the stored value. */
const KEEP_IF_MISSING = new Set(['media']);

function table(name) {
  if (!Object.hasOwn(TABLES, name)) throw fail(422, 'unknown table');
  return TABLES[name];
}

export const PULL_LIMIT = 500;
export const PUSH_LIMIT = 500;

export class Sync {
  constructor(db) {
    this.db = db;
  }

  /** Rows changed after `after` (a seq number), oldest first. */
  async pull(userId, { table: name, after = 0, limit = PULL_LIMIT }) {
    const cols = Object.keys(table(name));
    const n = Math.min(Math.max(1, INT(limit)), PULL_LIMIT);
    const { rows } = await this.db.query(
      `select ${cols.join(', ')}, seq from ${name} where user_id = $1 and seq > $2 order by seq limit $3`,
      [userId, INT(after), n],
    );
    return { rows, next: rows.length ? rows[rows.length - 1].seq : INT(after), more: rows.length === n };
  }

  /**
   * Upserts rows. A row only replaces the stored one if its `updated_at` is
   * not older (last write wins, as on the devices).
   *
   * Writes for one account are serialised with an advisory lock. That keeps
   * seq numbers committing in order, so a device paging with "after seq N"
   * can never skip a row that was still being written.
   */
  async push(userId, { table: name, rows }) {
    const spec = table(name);
    if (!Array.isArray(rows)) throw fail(422, 'rows must be a list');
    if (rows.length > PUSH_LIMIT) throw fail(413, `at most ${PUSH_LIMIT} rows per push`);
    const cols = Object.keys(spec);
    // The same id twice in one statement is an error in Postgres: keep the newest.
    const byId = new Map();
    for (const r of rows) {
      const row = Object.fromEntries(cols.map((c) => [c, spec[c](r?.[c])]));
      const seen = byId.get(row.id);
      if (!seen || seen.updated_at <= row.updated_at) byId.set(row.id, row);
    }
    const clean = [...byId.values()].map((row) => cols.map((c) => row[c]));
    if (!clean.length) return { ok: true, count: 0 };

    const values = [];
    const params = [userId];
    for (const row of clean) {
      values.push(`($1, ${row.map((v) => { params.push(v); return `$${params.length}`; }).join(', ')})`);
    }
    const updates = cols
      .filter((c) => c !== 'id')
      .map((c) => (KEEP_IF_MISSING.has(c) ? `${c} = coalesce(excluded.${c}, ${name}.${c})` : `${c} = excluded.${c}`));
    const sql = `insert into ${name} (user_id, ${cols.join(', ')}) values ${values.join(', ')}
      on conflict (user_id, id) do update set ${updates.join(', ')}, seq = nextval('sync_seq')
      where ${name}.updated_at <= excluded.updated_at`;
    await this.db.tx(async (c) => {
      await c.query(`select pg_advisory_xact_lock(hashtextextended($1::text, 0))`, [userId]);
      await c.query(sql, params);
    });
    return { ok: true, count: clean.length };
  }
}
