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
-- Every photo of a carousel, photo post or Pinterest board, as a JSON list of addresses.
alter table posts add column if not exists media text;

-- ---- social: profiles, friends, shared folders, chat ----

alter table users add column if not exists username text;
create unique index if not exists users_username on users (username);
alter table users add column if not exists invite_code text not null
  default substr(md5(random()::text || clock_timestamp()::text), 1, 12);
create unique index if not exists users_invite on users (invite_code);

-- Who added a post to someone else's shared folder. Not synced to devices.
alter table posts add column if not exists added_by uuid references users on delete set null;

-- Two rows per pair, one from each side: 'outgoing', 'incoming' or 'friends'.
create table if not exists friendships (
  user_id uuid not null references users on delete cascade,
  other_id uuid not null references users on delete cascade,
  state text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, other_id)
);
create index if not exists friendships_other on friendships (other_id);

-- A folder in owner_id's library that member_id can see ('viewer') or also change ('editor').
create table if not exists folder_members (
  owner_id uuid not null references users on delete cascade,
  folder_id text not null,
  member_id uuid not null references users on delete cascade,
  role text not null,
  added_at timestamptz not null default now(),
  primary key (owner_id, folder_id, member_id)
);
create index if not exists folder_members_member on folder_members (member_id);

create table if not exists conversations (
  id uuid primary key default gen_random_uuid(),
  kind text not null,
  direct_key text unique,
  title text not null default '',
  created_by uuid references users on delete set null,
  created_at timestamptz not null default now(),
  last_message_at timestamptz not null default now()
);

create table if not exists conversation_members (
  conversation_id uuid not null references conversations on delete cascade,
  user_id uuid not null references users on delete cascade,
  role text not null default 'member',
  joined_at timestamptz not null default now(),
  last_read_id bigint not null default 0,
  primary key (conversation_id, user_id)
);
create index if not exists conversation_members_user on conversation_members (user_id);

create table if not exists messages (
  id bigserial primary key,
  conversation_id uuid not null references conversations on delete cascade,
  sender_id uuid references users on delete set null,
  client_id text,
  kind text not null default 'text',
  body text not null default '',
  attachment jsonb,
  created_at timestamptz not null default now(),
  deleted_at timestamptz
);
create index if not exists messages_conversation on messages (conversation_id, id);
create unique index if not exists messages_client on messages (sender_id, client_id);
-- A preview of the first link in a text message, filled in shortly after it is sent.
alter table messages add column if not exists preview jsonb;
alter table messages add column if not exists reply_to bigint references messages(id) on delete set null;

-- People you blocked: they cannot find you, send requests or see your public folders.
create table if not exists blocks (
  user_id uuid not null references users(id) on delete cascade,
  blocked_id uuid not null references users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, blocked_id)
);
create index if not exists blocks_blocked on blocks (blocked_id);

-- Folders their owners made public: listed in Explore, readable by anyone signed in.
create table if not exists public_folders (
  owner_id uuid not null references users(id) on delete cascade,
  folder_id text not null,
  published_at timestamptz not null default now(),
  primary key (owner_id, folder_id)
);
create index if not exists public_folders_new on public_folders (published_at desc);

create table if not exists folder_follows (
  owner_id uuid not null references users(id) on delete cascade,
  folder_id text not null,
  follower_id uuid not null references users(id) on delete cascade,
  followed_at timestamptz not null default now(),
  primary key (owner_id, folder_id, follower_id)
);
create index if not exists folder_follows_follower on folder_follows (follower_id);

-- Phones that get push notifications (Firebase Cloud Messaging).
create table if not exists push_tokens (
  token text primary key,
  user_id uuid not null references users(id) on delete cascade,
  platform text not null default 'android',
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_user on push_tokens (user_id);

-- Profiles: a short bio and a photo. avatar_v changes with each new photo so
-- its address changes and caches never show an old one.
alter table users add column if not exists bio text not null default '';
alter table users add column if not exists avatar_v int;
create table if not exists avatars (
  user_id uuid primary key references users(id) on delete cascade,
  mime text not null,
  data bytea not null
);

-- Up to which message each member's app has received the chat (delivered).
alter table conversation_members add column if not exists last_delivered_id bigint not null default 0;

-- Signing in on a computer by scanning a code with the signed-in phone.
-- The browser keeps the secret; the code only carries the id.
create table if not exists qr_logins (
  id text primary key,
  secret_hash text not null,
  user_agent text,
  user_id uuid references users(id) on delete cascade,
  scanned_at timestamptz,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);

-- One reaction per person per message.
create table if not exists message_reactions (
  message_id bigint not null references messages(id) on delete cascade,
  user_id uuid not null references users(id) on delete cascade,
  emoji text not null,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id)
);

-- Photos, videos and GIFs sent in chats, kept in pieces of CHUNK bytes so a
-- big video never sits in memory whole and can be played from any point.
-- Uploaded first, then attached to a message; uploads never sent are removed.
create table if not exists chat_media (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references conversations(id) on delete cascade,
  uploader_id uuid references users(id) on delete set null,
  message_id bigint references messages(id) on delete cascade,
  mime text not null,
  size bigint not null default 0,
  complete boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists chat_media_message on chat_media (message_id);
create index if not exists chat_media_unsent on chat_media (created_at) where message_id is null;
create table if not exists chat_media_chunks (
  media_id uuid not null references chat_media(id) on delete cascade,
  n int not null,
  data bytea not null,
  primary key (media_id, n)
);
alter table chat_media_chunks add column if not exists enc boolean not null default false;
-- People @mentioned in a group message (they get their own notification).
alter table messages add column if not exists mentions uuid[];
-- Group photos: photo_v changes with each new photo, like users.avatar_v.
alter table conversations add column if not exists photo_v int;
create table if not exists conversation_photos (
  conversation_id uuid primary key references conversations on delete cascade,
  mime text not null,
  data bytea not null
);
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
