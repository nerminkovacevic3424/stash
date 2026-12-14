import pg from 'pg';

// Postgres returns bigint (8-byte) columns as strings. Every bigint here is a
// millisecond timestamp or a sync sequence number, both far below 2^53.
pg.types.setTypeParser(20, (v) => Number(v));

/** The schema. Safe to run on every start: every statement is idempotent. */
export const SCHEMA = `
create table if not exists users (
  id uuid primary key default gen_random_uuid(),
  email text not null unique,
  name text not null default '',
  password_hash text not null,
  email_verified_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Signed-in devices. Only a hash of each token is stored, so a leaked
-- database cannot be used to sign in.
create table if not exists sessions (
  token_hash text primary key,
  user_id uuid not null references users on delete cascade,
  created_at timestamptz not null default now(),
  last_used_at timestamptz not null default now(),
  expires_at timestamptz not null,
  user_agent text
);
create index if not exists sessions_user on sessions (user_id);

-- One-time links sent by email: 'verify' (confirm address) and 'reset' (new password).
create table if not exists email_tokens (
  token_hash text primary key,
  user_id uuid not null references users on delete cascade,
  kind text not null,
  expires_at timestamptz not null,
  used_at timestamptz
);
create index if not exists email_tokens_user on email_tokens (user_id, kind);

-- The library, mirroring the app's local SQLite tables. Timestamps are client
-- epoch milliseconds; deletes are tombstones. seq is stamped by the server on
-- every write and is what devices page through ("everything after seq N").
create sequence if not exists sync_seq;

create table if not exists folders (
  user_id uuid not null references users on delete cascade,
  id text not null,
  name text not null,
  emoji text not null default '📁',
  color integer not null default 0,
  sort_order integer not null default 0,
  created_at bigint not null,
  updated_at bigint not null,
  deleted boolean not null default false,
  seq bigint not null default nextval('sync_seq'),
  primary key (user_id, id)
);
create index if not exists folders_sync on folders (user_id, seq);

create table if not exists posts (
  user_id uuid not null references users on delete cascade,
  id text not null,
  url text not null,
  source_url text not null,
  platform text not null,
  author text,
  author_name text,
  caption text,
  thumbnail_url text,
  note text,
  ai_description text,
  favorite integer not null default 0,
  watched integer not null default 0,
  tags text,
  ai_points text,
  ai_place text,
  folder_id text not null,
  created_at bigint not null,
  updated_at bigint not null,
  deleted boolean not null default false,
  seq bigint not null default nextval('sync_seq'),
  primary key (user_id, id)
);
create index if not exists posts_sync on posts (user_id, seq);
`;

/**
 * A small wrapper so the rest of the code needs only `query` and `tx`.
 * Null when DATABASE_URL is not set: accounts and sync are then switched off
 * and the rest of the backend works as before.
 */
export function connect(url = process.env.DATABASE_URL) {
  if (!url) return null;
  // Railway's private network (postgres.railway.internal) has no TLS; its
  // public proxy and most hosted databases need it.
  const local = /@(localhost|127\.0\.0\.1|[^/]*\.railway\.internal)[:/]/.test(url) || /sslmode=disable/.test(url);
  const pool = new pg.Pool({
    connectionString: url,
    max: Number(process.env.DATABASE_POOL_SIZE || 10),
    ssl: local || /sslmode=/.test(url) ? undefined : { rejectUnauthorized: false },
  });
  pool.on('error', (err) => console.error('postgres idle client error:', err.message));
  return {
    pool,
    query: (text, params) => pool.query(text, params),
    /** Runs `fn(client)` inside a transaction. */
    async tx(fn) {
      const client = await pool.connect();
      try {
        await client.query('begin');
        const result = await fn(client);
        await client.query('commit');
        return result;
      } catch (err) {
        await client.query('rollback').catch(() => {});
        throw err;
      } finally {
        client.release();
      }
    },
    migrate: () => pool.query(SCHEMA),
    end: () => pool.end(),
  };
}
