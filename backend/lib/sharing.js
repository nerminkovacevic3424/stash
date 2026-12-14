import { fail } from './accounts.js';
import { person, userId } from './social.js';
import { randomBytes } from 'node:crypto';
import { MEDIA } from './sync.js';

const ROLES = new Set(['viewer', 'editor']);
export const MAX_MEMBERS = 50;
const SHARED_POSTS_LIMIT = 2000;

/** A post's photo list from another person's device, or null if it is not one. */
const safeMedia = (v) => {
  try {
    return MEDIA(v);
  } catch {
    return null;
  }
};
const text = (v, max) => (v == null || v === '' ? null : String(v).slice(0, max));
const folderId = (v) => {
  const id = String(v ?? '');
  if (!id || id.length > 64) throw fail(422, 'Unknown folder', 'bad_folder');
  return id;
};

/**
 * Folders shared with friends. A shared folder stays in its owner's library;
 * members read it here, and editors' changes are written into the owner's
 * library, so the owner's devices receive them with their normal sync.
 * Private notes on posts are never shown to members.
 */
export class Sharing {
  constructor(db, hub, social) {
    this.db = db;
    this.hub = hub;
    this.social = social;
  }

  async #folder(ownerId, id) {
    const { rows } = await this.db.query(
      `select f.id, f.name, f.emoji, f.color, u.id as owner_id, u.name as owner_name, u.username as owner_username, u.avatar_v as owner_avatar
       from folders f join users u on u.id = f.user_id
       where f.user_id = $1 and f.id = $2 and not f.deleted`,
      [ownerId, id],
    );
    if (!rows.length) throw fail(404, 'This folder is not shared with you any more', 'not_found');
    return rows[0];
  }

  /** Your role on a folder: owner, editor or viewer. Throws if you have none. */
  async role(user, ownerId, id) {
    const folder = await this.#folder(ownerId, id);
    if (ownerId === user.id) return { folder, role: 'owner' };
    const { rows } = await this.db.query(
      `select role from folder_members where owner_id = $1 and folder_id = $2 and member_id = $3`,
      [ownerId, id, user.id],
    );
    if (rows.length) return { folder, role: rows[0].role };
    if ((await this.#isPublic(ownerId, id)) && !(await this.social.blocked(user.id, ownerId))) return { folder, role: 'public' };
    throw fail(404, 'This folder is not shared with you any more', 'not_found');
  }

  async #isPublic(ownerId, id) {
    const { rows } = await this.db.query(`select 1 from public_folders where owner_id = $1 and folder_id = $2`, [ownerId, id]);
    return rows.length > 0;
  }

  /** Makes a folder of yours public (listed in Explore) or private again. Going private drops its followers. */
  async setPublic(user, { folderId: f, public: on }) {
    const id = folderId(f);
    await this.#folder(user.id, id);
    let followers = [];
    if (on) {
      await this.db.query(`insert into public_folders (owner_id, folder_id) values ($1, $2) on conflict do nothing`, [user.id, id]);
    } else {
      const { rows } = await this.db.query(`delete from folder_follows where owner_id = $1 and folder_id = $2 returning follower_id`, [user.id, id]);
      followers = rows.map((r) => r.follower_id);
      await this.db.query(`delete from public_folders where owner_id = $1 and folder_id = $2`, [user.id, id]);
    }
    this.hub.send([user.id, ...followers], 'shared', { ownerId: user.id, folderId: id });
    return { public: !!on };
  }

  /**
   * Public folders from everyone, except your own and people blocked either
   * way. sort: 'new' (recently published or changed) or 'popular' (followers).
   */
  async explore(user, { sort, query, offset }) {
    const skip = Math.max(0, Math.min(Number(offset) || 0, 1000));
    const q = String(query ?? '').trim().toLowerCase().slice(0, 60);
    const order = sort === 'popular' ? 'followers desc, changed_at desc nulls last' : 'coalesce(changed_at, extract(epoch from pf.published_at) * 1000) desc';
    const { rows } = await this.db.query(
      `select * from (
         select f.id, f.name, f.emoji, f.color, pf.published_at,
                u.id as owner_id, u.name as owner_name, u.username as owner_username, u.avatar_v as owner_avatar,
                (select count(*)::int from posts p where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted) as count,
                (select max(p.updated_at) from posts p where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted) as changed_at,
                (select count(*)::int from folder_follows ff where ff.owner_id = pf.owner_id and ff.folder_id = pf.folder_id) as followers,
                exists (select 1 from folder_follows ff where ff.owner_id = pf.owner_id and ff.folder_id = pf.folder_id and ff.follower_id = $1) as following,
                exists (select 1 from folder_members fm where fm.owner_id = pf.owner_id and fm.folder_id = pf.folder_id and fm.member_id = $1) as shared,
                array(select p.thumbnail_url from posts p
                      where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted and p.thumbnail_url is not null
                      order by p.created_at desc limit 4) as covers
         from public_folders pf
         join folders f on f.user_id = pf.owner_id and f.id = pf.folder_id and not f.deleted
         join users u on u.id = pf.owner_id
         where pf.owner_id != $1
           and not exists (select 1 from blocks b where (b.user_id = $1 and b.blocked_id = pf.owner_id) or (b.user_id = pf.owner_id and b.blocked_id = $1))
           and ($3 = '' or lower(f.name) like '%' || $3 || '%' or lower(u.name) like '%' || $3 || '%' or u.username like $3 || '%')
       ) pf
       where count > 0
       order by ${order}
       limit 30 offset $2`,
      [user.id, skip, q.replace(/[\\%_]/g, (c) => `\\${c}`)],
    );
    return {
      folders: rows.map((r) => ({
        ownerId: r.owner_id,
        folderId: r.id,
        name: r.name,
        emoji: r.emoji,
        color: r.color,
        owner: person(r, 'owner_'),
        count: r.count,
        followers: r.followers,
        following: r.following,
        shared: r.shared,
        covers: r.covers ?? [],
        changedAt: r.changed_at,
      })),
      more: rows.length === 30,
    };
  }

  async follow(user, { ownerId: o, folderId: f }) {
    const ownerId = userId(o);
    const id = folderId(f);
    if (ownerId === user.id) throw fail(422, 'That is your own folder', 'self');
    const { role } = await this.role(user, ownerId, id);
    if (role !== 'public' && role !== 'follower') throw fail(422, 'This folder is already shared with you', 'already_member');
    await this.db.query(`insert into folder_follows (owner_id, folder_id, follower_id) values ($1, $2, $3) on conflict do nothing`, [ownerId, id, user.id]);
    this.hub.send([user.id, ownerId], 'shared', { ownerId, folderId: id });
    return { following: true };
  }

  async unfollow(user, { ownerId: o, folderId: f }) {
    const ownerId = userId(o);
    const id = folderId(f);
    await this.db.query(`delete from folder_follows where owner_id = $1 and folder_id = $2 and follower_id = $3`, [ownerId, id, user.id]);
    this.hub.send([user.id, ownerId], 'shared', { ownerId, folderId: id });
    return { following: false };
  }

  async #members(ownerId, id) {
    const { rows } = await this.db.query(
      `select u.id, u.name, u.username, u.avatar_v as avatar, m.role from folder_members m join users u on u.id = m.member_id
       where m.owner_id = $1 and m.folder_id = $2 order by m.added_at`,
      [ownerId, id],
    );
    return rows.map((r) => ({ ...person(r), role: r.role }));
  }

  /** Who a folder of yours is shared with. */
  async members(user, { folderId: f }) {
    const id = folderId(f);
    await this.#folder(user.id, id);
    return { members: await this.#members(user.id, id) };
  }

  /** Shares a folder of yours with a friend, changes their role, or stops sharing (role null). */
  async setMember(user, { folderId: f, userId: m, role }) {
    const id = folderId(f);
    const member = userId(m);
    await this.#folder(user.id, id);
    if (role == null) {
      await this.db.query(`delete from folder_members where owner_id = $1 and folder_id = $2 and member_id = $3`, [user.id, id, member]);
    } else {
      if (!ROLES.has(role)) throw fail(422, 'Unknown role', 'bad_role');
      if (!(await this.social.areFriends(user.id, member))) throw fail(403, 'You can only share with friends', 'not_friends');
      const { rows } = await this.db.query(`select count(*)::int n from folder_members where owner_id = $1 and folder_id = $2`, [user.id, id]);
      if (rows[0].n >= MAX_MEMBERS) throw fail(422, `A folder can be shared with at most ${MAX_MEMBERS} people`, 'too_many');
      await this.db.query(
        `insert into folder_members (owner_id, folder_id, member_id, role) values ($1, $2, $3, $4)
         on conflict (owner_id, folder_id, member_id) do update set role = excluded.role`,
        [user.id, id, member, role],
      );
    }
    this.hub.send([member, user.id], 'shared', { ownerId: user.id, folderId: id });
    return { members: await this.#members(user.id, id) };
  }

  /** Folders friends share with you, and how many people see each of yours. */
  async list(user) {
    const { rows } = await this.db.query(
      `select f.id, f.name, f.emoji, f.color, m.role, m.added_at,
              u.id as owner_id, u.name as owner_name, u.username as owner_username, u.avatar_v as owner_avatar,
              (select count(*)::int from posts p where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted) as count,
              (select max(p.updated_at) from posts p where p.user_id = f.user_id and p.folder_id = f.id) as changed_at,
              array(select p.thumbnail_url from posts p
                    where p.user_id = f.user_id and p.folder_id = f.id and not p.deleted and p.thumbnail_url is not null
                    order by p.created_at desc limit 4) as covers
       from (
         select owner_id, folder_id, role, added_at from folder_members where member_id = $1
         union all
         -- Public folders you follow (unless a friend also shared them with you).
         select ff.owner_id, ff.folder_id, 'follower', ff.followed_at from folder_follows ff
         join public_folders pf on pf.owner_id = ff.owner_id and pf.folder_id = ff.folder_id
         where ff.follower_id = $1
           and not exists (select 1 from folder_members x where x.owner_id = ff.owner_id and x.folder_id = ff.folder_id and x.member_id = $1)
       ) m
       join folders f on f.user_id = m.owner_id and f.id = m.folder_id and not f.deleted
       join users u on u.id = m.owner_id
       order by changed_at desc nulls last, m.added_at desc`,
      [user.id],
    );
    const mine = await this.db.query(
      `select m.folder_id, count(*)::int as members from folder_members m
       join folders f on f.user_id = m.owner_id and f.id = m.folder_id and not f.deleted
       where m.owner_id = $1 group by m.folder_id`,
      [user.id],
    );
    return {
      shared: rows.map((r) => ({
        ownerId: r.owner_id,
        folderId: r.id,
        name: r.name,
        emoji: r.emoji,
        color: r.color,
        role: r.role,
        owner: person(r, 'owner_'),
        count: r.count,
        covers: r.covers ?? [],
        changedAt: r.changed_at,
      })),
      mine: Object.fromEntries(mine.rows.map((r) => [r.folder_id, r.members])),
      // Your public folders, with how many people follow each.
      public: Object.fromEntries((await this.db.query(
        `select pf.folder_id, (select count(*)::int from folder_follows ff where ff.owner_id = pf.owner_id and ff.folder_id = pf.folder_id) as followers
         from public_folders pf join folders f on f.user_id = pf.owner_id and f.id = pf.folder_id and not f.deleted
         where pf.owner_id = $1`,
        [user.id],
      )).rows.map((r) => [r.folder_id, r.followers])),
    };
  }

  /** A shared folder and its posts, newest first. */
  async posts(user, { ownerId: o, folderId: f }) {
    const ownerId = userId(o);
    const id = folderId(f);
    const { folder, role } = await this.role(user, ownerId, id);
    const { rows } = await this.db.query(
      `select p.id, p.url, p.source_url, p.platform, p.author, p.author_name, p.caption, p.thumbnail_url, p.media,
              p.ai_description, p.tags, p.ai_points, p.ai_place, p.created_at, p.updated_at,
              a.id as by_id, a.name as by_name, a.username as by_username, a.avatar_v as by_avatar
       from posts p left join users a on a.id = p.added_by
       where p.user_id = $1 and p.folder_id = $2 and not p.deleted
       order by p.created_at desc limit ${SHARED_POSTS_LIMIT}`,
      [ownerId, id],
    );
    return {
      folder: {
        ownerId,
        folderId: id,
        name: folder.name,
        emoji: folder.emoji,
        color: folder.color,
        role,
        owner: person(folder, 'owner_'),
        public: await this.#isPublic(ownerId, id),
        following: (await this.db.query(
          `select 1 from folder_follows where owner_id = $1 and folder_id = $2 and follower_id = $3`,
          [ownerId, id, user.id],
        )).rows.length > 0,
      },
      members: role === 'owner' || role === 'editor' ? await this.#members(ownerId, id) : [],
      posts: rows.map(({ by_id, by_name, by_username, by_avatar, ...p }) => ({ ...p, addedBy: person({ id: by_id, name: by_name, username: by_username, avatar: by_avatar }) })),
    };
  }

  /** Runs `fn` while holding the owner's sync lock, as a device push does (keeps seq order). */
  #asOwner(ownerId, fn) {
    return this.db.tx(async (c) => {
      await c.query(`select pg_advisory_xact_lock(hashtextextended($1::text, 0))`, [ownerId]);
      return fn(c);
    });
  }

  /** An editor (or the owner) adds a post to a shared folder. */
  async add(user, { ownerId: o, folderId: f, post }) {
    const ownerId = userId(o);
    const id = folderId(f);
    const { role } = await this.role(user, ownerId, id);
    if (role !== 'owner' && role !== 'editor') throw fail(403, 'You can look at this folder but not change it', 'read_only');
    const url = text(post?.url, 4000);
    if (!url) throw fail(422, 'missing link', 'bad_post');
    const result = await this.#asOwner(ownerId, async (c) => {
      const { rows: same } = await c.query(
        `select id, folder_id from posts where user_id = $1 and url = $2 and not deleted limit 1`,
        [ownerId, url],
      );
      if (same.length) {
        if (same[0].folder_id === id) return { id: same[0].id, existing: true };
        throw fail(409, 'The owner already saved this link in another folder', 'duplicate');
      }
      const now = Date.now();
      const newId = `shr_${randomBytes(9).toString('base64url')}`;
      await c.query(
        `insert into posts (user_id, id, url, source_url, platform, author, author_name, caption, thumbnail_url,
                            ai_description, tags, folder_id, created_at, updated_at, added_by, media)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $13, $14, $15)`,
        [
          ownerId, newId, url, text(post.source_url, 4000) ?? url, text(post.platform, 32) ?? 'other',
          text(post.author, 200), text(post.author_name, 400), text(post.caption, 20000), text(post.thumbnail_url, 4000),
          text(post.ai_description, 2000), text(post.tags, 2000), id, now, user.id, safeMedia(post.media),
        ],
      );
      return { id: newId, existing: false };
    });
    if (!result.existing) await this.changed(ownerId, [id]);
    return result;
  }

  /** An editor (or the owner) removes a post from a shared folder. */
  async remove(user, { ownerId: o, folderId: f, postId }) {
    const ownerId = userId(o);
    const id = folderId(f);
    const { role } = await this.role(user, ownerId, id);
    if (role !== 'owner' && role !== 'editor') throw fail(403, 'You can look at this folder but not change it', 'read_only');
    const { rowCount } = await this.#asOwner(ownerId, (c) =>
      c.query(
        `update posts set deleted = true, updated_at = greatest(updated_at + 1, $4), seq = nextval('sync_seq')
         where user_id = $1 and folder_id = $2 and id = $3 and not deleted`,
        [ownerId, id, String(postId ?? ''), Date.now()],
      ),
    );
    if (rowCount) await this.changed(ownerId, [id]);
    return { ok: true, removed: rowCount > 0 };
  }

  /** Stop seeing a folder someone shared with you. */
  async leave(user, { ownerId: o, folderId: f }) {
    const ownerId = userId(o);
    const id = folderId(f);
    await this.db.query(`delete from folder_members where owner_id = $1 and folder_id = $2 and member_id = $3`, [ownerId, id, user.id]);
    this.hub.send([user.id, ownerId], 'shared', { ownerId, folderId: id });
    return { ok: true };
  }

  /**
   * Tells the owner's devices to sync and members of the owner's shared folders
   * to refresh. Called after any change to the owner's library. With no folder
   * list every shared folder of the owner counts (a post may have moved out).
   */
  async changed(ownerId, folderIds = null, { fromOwnerDevice = false } = {}) {
    if (!fromOwnerDevice) this.hub.send([ownerId], 'sync');
    const { rows } = await this.db.query(
      `select distinct member_id, folder_id from (
         select member_id, folder_id from folder_members where owner_id = $1
         union all select follower_id, folder_id from folder_follows where owner_id = $1
       ) x ${folderIds ? 'where folder_id = any($2)' : ''}`,
      folderIds ? [ownerId, folderIds] : [ownerId],
    );
    const byFolder = new Map();
    for (const r of rows) byFolder.set(r.folder_id, [...(byFolder.get(r.folder_id) ?? []), r.member_id]);
    for (const [folder, members] of byFolder) this.hub.send(members, 'shared', { ownerId, folderId: folder });
  }
}
