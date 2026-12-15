import { fail, normalizeEmail, publicUser, avatarPath } from './accounts.js';

/** What other people may see of an account. Never the email. */
export const person = (r, prefix = '') =>
  r[`${prefix}id`] == null
    ? null
    : { id: r[`${prefix}id`], name: r[`${prefix}name`] ?? '', username: r[`${prefix}username`] ?? null, avatar: avatarPath(r[`${prefix}id`], r[`${prefix}avatar`]) };

const RESERVED = new Set(['admin', 'administrator', 'swoopsy', 'support', 'help', 'api', 'www', 'root', 'system', 'me', 'invite']);

export function normalizeUsername(value) {
  const u = String(value ?? '').trim().replace(/^@/, '').toLowerCase();
  if (!/^[a-z0-9_.]{3,20}$/.test(u) || /^\.|\.$|\.\./.test(u)) {
    throw fail(422, 'Use 3 to 20 letters, numbers, _ or . (no dot at the start or end)', 'bad_username');
  }
  if (RESERVED.has(u)) throw fail(409, 'That username is taken', 'username_taken');
  return u;
}

const isUuid = (v) => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
export function userId(v) {
  if (!isUuid(v)) throw fail(422, 'Unknown person', 'bad_user');
  return v.toLowerCase();
}

export const displayName = (u) => u.name || (u.username ? `@${u.username}` : 'Someone');
const likeEscape = (s) => s.replace(/[\\%_]/g, (c) => `\\${c}`);
const newInviteCode = `substr(md5(random()::text || clock_timestamp()::text), 1, 12)`;
export const MAX_PENDING = 200;

/** Profiles and friends. */
export class Social {
  constructor(db, hub) {
    this.db = db;
    this.hub = hub;
    /** Set by the server: phone notifications (lib/push.js). */
    this.push = null;
  }

  /** True when either of the two blocked the other. */
  async blocked(a, b, client = this.db) {
    const { rows } = await client.query(
      `select 1 from blocks where (user_id = $1 and blocked_id = $2) or (user_id = $2 and blocked_id = $1) limit 1`,
      [a, b],
    );
    return rows.length > 0;
  }

  /**
   * Blocks someone: ends the friendship and any request, stops sharing folders
   * and following public folders both ways. They can no longer find you,
   * ask to be friends or see your public folders. They are not told.
   */
  async block(user, { userId: id }) {
    const other = userId(id);
    if (other === user.id) throw fail(422, 'That is you', 'self');
    const { rows } = await this.db.query(`select 1 from users where id = $1`, [other]);
    if (!rows.length) throw fail(404, 'That person was not found', 'not_found');
    await this.db.tx(async (c) => {
      await c.query(`insert into blocks (user_id, blocked_id) values ($1, $2) on conflict do nothing`, [user.id, other]);
      await c.query(`delete from friendships where (user_id = $1 and other_id = $2) or (user_id = $2 and other_id = $1)`, [user.id, other]);
      await c.query(`delete from folder_members where (owner_id = $1 and member_id = $2) or (owner_id = $2 and member_id = $1)`, [user.id, other]);
      await c.query(`delete from folder_follows where (owner_id = $1 and follower_id = $2) or (owner_id = $2 and follower_id = $1)`, [user.id, other]);
    });
    this.hub.send([user.id, other], 'friends');
    this.hub.send([user.id, other], 'shared');
    return { ok: true };
  }

  async unblock(user, { userId: id }) {
    await this.db.query(`delete from blocks where user_id = $1 and blocked_id = $2`, [user.id, userId(id)]);
    this.hub.send([user.id], 'friends');
    return { ok: true };
  }

  /** People you blocked. */
  async blockedList(user) {
    const { rows } = await this.db.query(
      `select u.id, u.name, u.username, u.avatar_v as avatar from blocks b join users u on u.id = b.blocked_id where b.user_id = $1 order by b.created_at desc`,
      [user.id],
    );
    return { blocked: rows.map((r) => person(r)) };
  }

  async setUsername(user, { username }) {
    const u = normalizeUsername(username);
    try {
      const { rows } = await this.db.query(`update users set username = $2, updated_at = now() where id = $1 returning *`, [user.id, u]);
      return { user: publicUser(rows[0]) };
    } catch (err) {
      if (err.code === '23505') throw fail(409, 'That username is taken', 'username_taken');
      throw err;
    }
  }

  /** A new personal invite link; the old one stops working. */
  async resetInvite(user) {
    const { rows } = await this.db.query(`update users set invite_code = ${newInviteCode} where id = $1 returning *`, [user.id]);
    return { user: publicUser(rows[0]) };
  }

  /** Who an invite link belongs to. Open, so the page can show it before sign-in. */
  async inviteLookup({ code }) {
    const c = String(code ?? '').trim();
    const { rows } = c ? await this.db.query(`select id, name, username, avatar_v as avatar from users where invite_code = $1`, [c]) : { rows: [] };
    if (!rows.length) throw fail(404, 'This invite link does not work any more. Ask for a new one.', 'bad_invite');
    return { person: person(rows[0]) };
  }

  /** Someone's profile: photo, bio, how you know them and their public folders. */
  async profile(user, { userId: id }) {
    const other = userId(id);
    const { rows } = await this.db.query(`select id, name, username, avatar_v as avatar, bio, created_at from users where id = $1`, [other]);
    // Blocked either way: look exactly like someone who does not exist.
    if (!rows.length || (other !== user.id && (await this.blocked(user.id, other)))) {
      throw fail(404, 'That person was not found', 'not_found');
    }
    const { rows: folders } = await this.db.query(
      `select f.id, f.name, f.emoji, f.color,
              (select count(*)::int from posts p where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted) as count,
              (select max(p.updated_at) from posts p where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted) as changed_at,
              (select count(*)::int from folder_follows ff where ff.owner_id = pf.owner_id and ff.folder_id = pf.folder_id) as followers,
              exists (select 1 from folder_follows ff where ff.owner_id = pf.owner_id and ff.folder_id = pf.folder_id and ff.follower_id = $2) as following,
              exists (select 1 from folder_members fm where fm.owner_id = pf.owner_id and fm.folder_id = pf.folder_id and fm.member_id = $2) as shared,
              array(select p.thumbnail_url from posts p
                    where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted and p.thumbnail_url is not null
                    order by p.created_at desc limit 4) as covers
       from public_folders pf join folders f on f.user_id = pf.owner_id and f.id = pf.folder_id and not f.deleted
       where pf.owner_id = $1 order by pf.published_at desc limit 50`,
      [other, user.id],
    );
    const { rows: n } = await this.db.query(`select count(*)::int as n from friendships where user_id = $1 and state = 'friends'`, [other]);
    return {
      profile: {
        ...person(rows[0]),
        bio: rows[0].bio ?? '',
        state: other === user.id ? 'self' : await this.state(user.id, other),
        friends: n[0].n,
        joinedAt: rows[0].created_at,
        publicFolders: folders.map(({ changed_at, covers, ...f }) => ({ ...f, covers: covers ?? [], changedAt: changed_at })),
      },
    };
  }

  /** Friend state of `other` as seen by `me`: none, outgoing, incoming or friends. */
  async state(me, other, client = this.db) {
    const { rows } = await client.query(`select state from friendships where user_id = $1 and other_id = $2`, [me, other]);
    return rows[0]?.state ?? 'none';
  }

  async areFriends(a, b, client = this.db) {
    return (await this.state(a, b, client)) === 'friends';
  }

  /**
   * Find people by @username or name, or by their exact email address.
   * An email only ever finds a whole, exact match, so emails cannot be listed.
   */
  async search(user, { query }) {
    const q = String(query ?? '').trim().slice(0, 100);
    let rows;
    if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(q)) {
      ({ rows } = await this.db.query(
        `select u.id, u.name, u.username, u.avatar_v as avatar, f.state from users u
         left join friendships f on f.user_id = $1 and f.other_id = u.id
         where u.email = $2 and u.id != $1 and not exists (select 1 from blocks b where (b.user_id = $1 and b.blocked_id = u.id) or (b.user_id = u.id and b.blocked_id = $1))`,
        [user.id, normalizeEmail(q)],
      ));
    } else {
      const term = q.replace(/^@/, '').toLowerCase();
      if (term.length < 2) return { people: [] };
      const like = likeEscape(term);
      ({ rows } = await this.db.query(
        `select u.id, u.name, u.username, u.avatar_v as avatar, f.state from users u
         left join friendships f on f.user_id = $1 and f.other_id = u.id
         where u.id != $1 and not exists (select 1 from blocks b where (b.user_id = $1 and b.blocked_id = u.id) or (b.user_id = u.id and b.blocked_id = $1))
           and (u.username like $2 || '%' or lower(u.name) like $2 || '%' or lower(u.name) like '% ' || $2 || '%')
         order by (u.username = $3) desc, (f.state = 'friends') desc nulls last, u.username nulls last, u.name
         limit 20`,
        [user.id, like, term],
      ));
    }
    return { people: rows.map((r) => ({ ...person(r), state: r.state ?? 'none' })) };
  }

  async friends(user) {
    const { rows } = await this.db.query(
      `select u.id, u.name, u.username, u.avatar_v as avatar, f.state, f.created_at from friendships f join users u on u.id = f.other_id
       where f.user_id = $1 order by lower(coalesce(nullif(u.name, ''), u.username, '')), u.id`,
      [user.id],
    );
    const pick = (s) => rows.filter((r) => r.state === s).map((r) => ({ ...person(r), since: r.created_at }));
    return { friends: pick('friends'), incoming: pick('incoming'), outgoing: pick('outgoing') };
  }

  async #target(user, { userId: id, code, username }) {
    let rows;
    if (code) ({ rows } = await this.db.query(`select id from users where invite_code = $1`, [String(code)]));
    else if (username) ({ rows } = await this.db.query(`select id from users where username = $1`, [String(username).replace(/^@/, '').toLowerCase()]));
    else ({ rows } = await this.db.query(`select id from users where id = $1`, [userId(id)]));
    if (!rows.length) throw fail(404, code ? 'This invite link does not work any more.' : 'That person was not found', 'not_found');
    if (rows[0].id === user.id) throw fail(422, 'That is you', 'self');
    // Blocked either way: look exactly like someone who does not exist.
    if (await this.blocked(user.id, rows[0].id)) throw fail(404, code ? 'This invite link does not work any more.' : 'That person was not found', 'not_found');
    return rows[0].id;
  }

  /** Sends a friend request, or accepts theirs if they already asked. */
  async request(user, body) {
    const other = await this.#target(user, body);
    const state = await this.db.tx(async (c) => {
      await c.query(`select pg_advisory_xact_lock(hashtextextended($1::text, 1))`, [[user.id, other].sort().join(':')]);
      const now = await this.state(user.id, other, c);
      if (now === 'friends' || now === 'outgoing') return now;
      if (now === 'incoming') {
        await c.query(`update friendships set state = 'friends', created_at = now() where (user_id = $1 and other_id = $2) or (user_id = $2 and other_id = $1)`, [user.id, other]);
        return 'friends';
      }
      const { rows } = await c.query(`select count(*)::int n from friendships where user_id = $1 and state = 'outgoing'`, [user.id]);
      if (rows[0].n >= MAX_PENDING) throw fail(429, 'You have too many requests waiting. Cancel some first.', 'too_many');
      await c.query(
        `insert into friendships (user_id, other_id, state) values ($1, $2, 'outgoing'), ($2, $1, 'incoming')`,
        [user.id, other],
      );
      return 'outgoing';
    });
    this.hub.send([user.id, other], 'friends');
    if (state === 'outgoing') this.push?.notify([other], { title: 'Friend request', body: `${displayName(user)} wants to be friends`, data: { type: 'friends' } });
    if (state === 'friends') this.push?.notify([other], { title: 'New friend', body: `${displayName(user)} accepted your friend request`, data: { type: 'friends' } });
    return { state, userId: other };
  }

  /** Accepts or declines a request someone sent you. */
  async respond(user, { userId: id, accept }) {
    const other = userId(id);
    if ((await this.state(user.id, other)) !== 'incoming') throw fail(404, 'That request is gone', 'not_found');
    if (accept) {
      await this.db.query(
        `update friendships set state = 'friends', created_at = now() where (user_id = $1 and other_id = $2) or (user_id = $2 and other_id = $1)`,
        [user.id, other],
      );
    } else {
      await this.#unlink(user.id, other);
    }
    this.hub.send([user.id, other], 'friends');
    if (accept) this.push?.notify([other], { title: 'New friend', body: `${displayName(user)} accepted your friend request`, data: { type: 'friends' } });
    return { state: accept ? 'friends' : 'none' };
  }

  /** Cancels a request you sent, or unfriends. Unfriending also stops sharing folders both ways. */
  async remove(user, { userId: id }) {
    const other = userId(id);
    await this.#unlink(user.id, other);
    const { rowCount } = await this.db.query(
      `delete from folder_members where (owner_id = $1 and member_id = $2) or (owner_id = $2 and member_id = $1)`,
      [user.id, other],
    );
    this.hub.send([user.id, other], 'friends');
    if (rowCount) this.hub.send([user.id, other], 'shared');
    return { state: 'none' };
  }

  #unlink(a, b) {
    return this.db.query(`delete from friendships where (user_id = $1 and other_id = $2) or (user_id = $2 and other_id = $1)`, [a, b]);
  }

  /** Small counts for badges: friend requests waiting and unread messages. */
  async summary(user) {
    const { rows } = await this.db.query(
      `select
         (select count(*)::int from friendships where user_id = $1 and state = 'incoming') as requests,
         (select coalesce(sum((select count(*) from messages m
             where m.conversation_id = cm.conversation_id and m.id > cm.last_read_id
               and m.sender_id is distinct from $1 and m.deleted_at is null)), 0)::int
          from conversation_members cm where cm.user_id = $1) as unread`,
      [user.id],
    );
    return rows[0];
  }
}
