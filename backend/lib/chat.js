import { fail, avatarPath, readPhoto } from './accounts.js';

export const groupPhotoPath = (id, v) => (v == null ? null : `/v1/group-photos/${id}?v=${v}`);
const MAX_MENTIONS = 20;
import { person, userId } from './social.js';
import { firstLink, linkPreview } from './preview.js';
import { ChatMedia } from './chatmedia.js';
import { Cipher } from './crypt.js';

export const MAX_GROUP = 50;
const MAX_TEXT = 4000;
const PAGE = 50;

const convId = (v) => {
  const id = String(v ?? '');
  if (!/^[0-9a-f-]{36}$/i.test(id)) throw fail(404, 'Chat not found', 'not_found');
  return id.toLowerCase();
};
const cleanTitle = (t) => String(t ?? '').trim().replace(/\s+/g, ' ').slice(0, 80);
const str = (v, max) => (v == null || v === '' ? null : String(v).slice(0, max));
const displayName = (u) => u.name || (u.username ? `@${u.username}` : 'Someone');

/** A shared post or folder, cut down to what a chat card shows. */
function cleanAttachment(a) {
  if (a == null) return null;
  if (a.type === 'post') {
    const url = str(a.url, 4000);
    if (!url) throw fail(422, 'missing link', 'bad_attachment');
    return {
      type: 'post', url, title: str(a.title, 300), thumbnail: str(a.thumbnail, 4000),
      platform: str(a.platform, 32), author: str(a.author, 200), description: str(a.description, 1000),
    };
  }
  if (a.type === 'folder') {
    return {
      type: 'folder', ownerId: userId(a.ownerId), folderId: str(a.folderId, 64), name: str(a.name, 200) ?? 'Folder',
      emoji: str(a.emoji, 32), color: Number.isFinite(Number(a.color)) ? Math.trunc(Number(a.color)) : 0,
    };
  }
  throw fail(422, 'Unknown attachment', 'bad_attachment');
}

/** Reactions grouped by emoji, most used first: [{ emoji, userIds }]. */
function groupReactions(list) {
  const by = new Map();
  for (const r of list ?? []) {
    if (!by.has(r.emoji)) by.set(r.emoji, []);
    by.get(r.emoji).push(r.userId);
  }
  return [...by].map(([emoji, userIds]) => ({ emoji, userIds })).sort((a, b) => b.userIds.length - a.userIds.length);
}

/** A single emoji (with skin tone or joined parts), nothing else. */
const EMOJI = /^(?:\p{Extended_Pictographic}|\p{Regional_Indicator})[\p{Extended_Pictographic}\p{Emoji_Modifier}\p{Emoji_Component}\u200d\ufe0f\u20e3]*$/u;
export const isEmoji = (v) => typeof v === 'string' && v.length <= 32 && EMOJI.test(v);

// Texts, attachments and previews are stored encrypted with the chat's id
// (see crypt.js); `cipher` opens them.
const message = (r, cipher) => ({
  id: r.id,
  conversationId: r.conversation_id,
  sender: person(r, 'sender_'),
  kind: r.kind,
  text: r.deleted_at ? '' : cipher.openText(r.body, r.conversation_id) ?? '',
  attachment: r.deleted_at ? null : cipher.openJson(r.attachment, r.conversation_id),
  // The first link's title, text and picture; arrives as an updated message a moment after the message itself.
  preview: r.deleted_at ? null : cipher.openJson(r.preview, r.conversation_id),
  reactions: r.deleted_at ? [] : groupReactions(r.reactions),
  // Members @mentioned in it; the text holds "@Name" for each.
  mentions: r.deleted_at ? [] : (r.mentions ?? []),
  // The message this one answers, as it is now (deleted shows as deleted).
  replyTo: r.deleted_at || !r.reply_to ? null : replyOf(r.reply_to, cipher, r.conversation_id),
  clientId: r.client_id,
  createdAt: r.created_at,
  deleted: r.deleted_at != null,
});

// A reply is always in the same chat as the message it answers.
const replyOf = (q, cipher, conversationId) => ({
  id: q.id,
  sender: q.sender_id ? { id: q.sender_id, name: q.sender_name, username: q.sender_username ?? null } : null,
  kind: q.kind,
  text: q.deleted ? '' : (cipher.openText(q.text, conversationId) ?? '').slice(0, 300),
  attachment: q.deleted ? null : cipher.openJson(q.attachment, conversationId),
  deleted: !!q.deleted,
});

const MESSAGE_COLS = `m.id, m.conversation_id, m.kind, m.body, m.attachment, m.preview, m.client_id, m.created_at, m.deleted_at, m.mentions,
  (select json_agg(json_build_object('emoji', r.emoji, 'userId', r.user_id) order by r.created_at)
     from message_reactions r where r.message_id = m.id) as reactions,
  (select json_build_object('id', q.id, 'kind', q.kind, 'text', q.body, 'attachment', q.attachment,
            'deleted', q.deleted_at is not null, 'sender_id', qs.id, 'sender_name', qs.name, 'sender_username', qs.username)
     from messages q left join users qs on qs.id = q.sender_id where q.id = m.reply_to) as reply_to,
  s.id as sender_id, s.name as sender_name, s.username as sender_username, s.avatar_v as sender_avatar`;

/** "📷 Photo", "🎥 3 videos", … with the caption after it. */
function mediaSummary(items, caption) {
  const kinds = new Set(items.map((i) => i.kind));
  const n = items.length;
  let what;
  if (kinds.size > 1) what = `📎 ${n} photos and videos`;
  else if (kinds.has('video')) what = n === 1 ? '🎥 Video' : `🎥 ${n} videos`;
  else if (kinds.has('gif')) what = n === 1 ? 'GIF' : `${n} GIFs`;
  else what = n === 1 ? '📷 Photo' : `📷 ${n} photos`;
  return caption ? `${what}: ${caption}` : what;
}

/** One-to-one and group chats between friends. */
export class Chat {
  constructor(db, hub, social, sharing, { previewer = linkPreview, cipher = new Cipher(null) } = {}) {
    this.db = db;
    this.hub = hub;
    this.social = social;
    this.sharing = sharing;
    this.previewer = previewer;
    this.cipher = cipher;
    this.media = new ChatMedia(db, cipher);
    /** Previews still being fetched, so tests (and shutdown) can wait for them. */
    this.pending = new Set();
  }

  /** Fetches the preview of a message's first link, stores it and sends the message again with it. */
  #preview(id, msgId, url) {
    const job = (async () => {
      const preview = await this.previewer(url).catch(() => null);
      if (!preview) return;
      const { rows } = await this.db.query(
        `update messages set preview = $2 where id = $1 and deleted_at is null returning id`,
        [msgId, this.cipher.json(preview, id)],
      );
      if (!rows.length) return;
      const { rows: out } = await this.db.query(`select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id where m.id = $1`, [msgId]);
      await this.#announce(id, message(out[0], this.cipher));
    })().catch((err) => console.error('link preview failed:', err?.message));
    this.pending.add(job);
    job.finally(() => this.pending.delete(job));
  }

  async #membership(userId, id, client = this.db) {
    const { rows } = await client.query(
      `select c.*, cm.role, cm.last_read_id from conversations c
       join conversation_members cm on cm.conversation_id = c.id and cm.user_id = $2
       where c.id = $1`,
      [id, userId],
    );
    if (!rows.length) throw fail(404, 'Chat not found', 'not_found');
    return rows[0];
  }

  async #memberIds(id, client = this.db) {
    const { rows } = await client.query(`select user_id from conversation_members where conversation_id = $1`, [id]);
    return rows.map((r) => r.user_id);
  }

  async #post(client, id, sender, { kind = 'text', text = '', attachment = null, clientId = null, replyTo = null, mentions = null }) {
    const { rows } = await client.query(
      `insert into messages (conversation_id, sender_id, kind, body, attachment, client_id, reply_to, mentions)
       values ($1, $2, $3, $4, $5, $6, $7, $8)
       on conflict (sender_id, client_id) do nothing returning id`,
      [id, sender, kind, this.cipher.text(text, id), attachment ? this.cipher.json(attachment, id) : null, clientId, replyTo, mentions?.length ? mentions : null],
    );
    let msgId = rows[0]?.id;
    let fresh = true;
    if (msgId == null) {
      // The same message sent twice (a retry after a lost answer): return the first.
      fresh = false;
      ({ rows: [{ id: msgId }] } = await client.query(`select id from messages where sender_id = $1 and client_id = $2`, [sender, clientId]));
    } else {
      await client.query(`update conversations set last_message_at = now() where id = $1`, [id]);
      if (sender) {
        await client.query(`update conversation_members set last_read_id = greatest(last_read_id, $3) where conversation_id = $1 and user_id = $2`, [id, sender, msgId]);
      }
    }
    const { rows: out } = await client.query(`select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id where m.id = $1`, [msgId]);
    return { message: message(out[0], this.cipher), fresh };
  }

  async #announce(id, msg) {
    this.hub.send(await this.#memberIds(id), 'message', { conversationId: id, message: msg });
  }

  async #system(client, id, actor, text) {
    return (await this.#post(client, id, actor.id, { kind: 'system', text })).message;
  }

  async #summary(userId, id) {
    const list = await this.#list(userId, id);
    if (!list.length) throw fail(404, 'Chat not found', 'not_found');
    return list[0];
  }

  async #list(userId, only = null) {
    const { rows } = await this.db.query(
      `select c.id, c.kind, c.title, c.photo_v, c.created_by, c.last_message_at, cm.role, cm.last_read_id,
              (select count(*)::int from messages m where m.conversation_id = c.id and m.id > cm.last_read_id
                 and m.sender_id is distinct from $1 and m.deleted_at is null) as unread,
              (select json_agg(json_build_object('id', u.id, 'name', u.name, 'username', u.username, 'avatar_v', u.avatar_v, 'role', o.role) order by o.joined_at)
                 from conversation_members o join users u on u.id = o.user_id where o.conversation_id = c.id) as members,
              (select coalesce(min(o.last_read_id), 0) from conversation_members o where o.conversation_id = c.id and o.user_id != $1) as read_up_to,
              (select coalesce(min(greatest(o.last_delivered_id, o.last_read_id)), 0) from conversation_members o
                 where o.conversation_id = c.id and o.user_id != $1) as delivered_up_to,
              (select row_to_json(x) from (select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id
                 where m.conversation_id = c.id order by m.id desc limit 1) x) as last
       from conversation_members cm join conversations c on c.id = cm.conversation_id
       where cm.user_id = $1 ${only ? 'and c.id = $2' : ''}
       order by c.last_message_at desc`,
      only ? [userId, only] : [userId],
    );
    const friends = new Set(
      (await this.db.query(`select other_id from friendships where user_id = $1 and state = 'friends'`, [userId])).rows.map((r) => r.other_id),
    );
    return rows.map((r) => {
      const members = (r.members ?? []).map(({ avatar_v, ...m }) => ({ ...m, avatar: avatarPath(m.id, avatar_v) }));
      const others = members.filter((m) => m.id !== userId);
      return {
        id: r.id,
        kind: r.kind,
        title: r.title,
        // The group's photo, or null (apps then show the members' faces).
        photo: groupPhotoPath(r.id, r.photo_v),
        role: r.role,
        unread: r.unread,
        lastReadId: r.last_read_id,
        // Your messages up to these ids reached everyone else's app / were read by everyone else.
        deliveredUpTo: Number(r.delivered_up_to),
        readUpTo: Number(r.read_up_to),
        updatedAt: r.last_message_at,
        members,
        lastMessage: r.last ? message(r.last, this.cipher) : null,
        // In a one-to-one chat you can only write while you are still friends.
        canSend: r.kind === 'group' || (others.length === 1 && friends.has(others[0].id)),
      };
    });
  }

  async conversations(user) {
    // Opening the app receives everything waiting for you.
    const { rows } = await this.db.query(
      `update conversation_members cm set last_delivered_id = x.top
       from (select conversation_id, max(id) as top from messages
             where conversation_id in (select conversation_id from conversation_members where user_id = $1)
             group by conversation_id) x
       where cm.user_id = $1 and x.conversation_id = cm.conversation_id and cm.last_delivered_id < x.top
       returning cm.conversation_id`,
      [user.id],
    );
    for (const r of rows) await this.#receipts(r.conversation_id);
    return { conversations: await this.#list(user.id) };
  }

  /**
   * Tells every member how far the others got, for the ticks under their own
   * messages: one tick sent, two delivered, two coloured read. In a group a
   * message counts as delivered or read once everyone else has it.
   */
  async #receipts(id) {
    const { rows } = await this.db.query(
      `select m.user_id,
              (select coalesce(min(o.last_read_id), 0) from conversation_members o where o.conversation_id = $1 and o.user_id != m.user_id) as r,
              (select coalesce(min(greatest(o.last_delivered_id, o.last_read_id)), 0) from conversation_members o
                 where o.conversation_id = $1 and o.user_id != m.user_id) as d
       from conversation_members m where m.conversation_id = $1`,
      [id],
    );
    for (const r of rows) {
      this.hub.send([r.user_id], 'receipt', { conversationId: id, readUpTo: Number(r.r), deliveredUpTo: Number(r.d) });
    }
  }

  /** Marks messages up to `upTo` as received by these members. */
  async #delivered(id, userIds, upTo, announce = true) {
    if (!userIds.length) return false;
    const { rows } = await this.db.query(
      `update conversation_members set last_delivered_id = $3
       where conversation_id = $1 and user_id = any($2) and last_delivered_id < $3 returning user_id`,
      [id, userIds, upTo],
    );
    if (rows.length && announce) await this.#receipts(id);
    return rows.length > 0;
  }

  /** The app got messages from the live stream or a notification. */
  async delivered(user, { conversationId, messageId }) {
    const id = convId(conversationId);
    await this.#membership(user.id, id);
    await this.#delivered(id, [user.id], Number(messageId) || 0);
    return { ok: true };
  }

  /** Opens (or creates) the one-to-one chat with a friend. */
  async direct(user, { userId: id }) {
    const other = userId(id);
    if (!(await this.social.areFriends(user.id, other))) throw fail(403, 'You can only message friends', 'not_friends');
    const key = [user.id, other].sort().join(':');
    const convIdNew = await this.db.tx(async (c) => {
      const { rows } = await c.query(
        `insert into conversations (kind, direct_key, created_by) values ('direct', $1, $2)
         on conflict (direct_key) do update set direct_key = excluded.direct_key returning id`,
        [key, user.id],
      );
      await c.query(
        `insert into conversation_members (conversation_id, user_id) values ($1, $2), ($1, $3) on conflict do nothing`,
        [rows[0].id, user.id, other],
      );
      return rows[0].id;
    });
    return { conversation: await this.#summary(user.id, convIdNew) };
  }

  /** Starts a group chat with some of your friends. */
  async group(user, { title, memberIds }) {
    const ids = [...new Set((Array.isArray(memberIds) ? memberIds : []).map(userId))].filter((i) => i !== user.id);
    if (!ids.length) throw fail(422, 'Pick at least one friend', 'no_members');
    if (ids.length + 1 > MAX_GROUP) throw fail(422, `A group can have at most ${MAX_GROUP} people`, 'too_many');
    for (const i of ids) if (!(await this.social.areFriends(user.id, i))) throw fail(403, 'You can only add friends', 'not_friends');
    const name = cleanTitle(title);
    const id = await this.db.tx(async (c) => {
      const { rows } = await c.query(`insert into conversations (kind, title, created_by) values ('group', $1, $2) returning id`, [name, user.id]);
      const cid = rows[0].id;
      await c.query(
        `insert into conversation_members (conversation_id, user_id, role)
         select $1, u, case when u = $2 then 'admin' else 'member' end from unnest($3::uuid[]) as u`,
        [cid, user.id, [user.id, ...ids]],
      );
      await this.#system(c, cid, user, `${displayName(user)} created the group${name ? ` "${name}"` : ''}`);
      return cid;
    });
    this.hub.send([user.id, ...ids], 'conversation', { conversationId: id });
    return { conversation: await this.#summary(user.id, id) };
  }

  /** Messages, oldest first. `after` for newer ones, `before` to page back; neither for the latest page. */
  async messages(user, { conversationId, before, after, limit }) {
    const id = convId(conversationId);
    await this.#membership(user.id, id);
    const n = Math.min(Math.max(1, Number(limit) || PAGE), 200);
    let rows;
    if (after != null) {
      ({ rows } = await this.db.query(
        `select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id
         where m.conversation_id = $1 and m.id > $2 order by m.id limit $3`,
        [id, Number(after) || 0, n],
      ));
    } else {
      ({ rows } = await this.db.query(
        `select * from (select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id
         where m.conversation_id = $1 ${before != null ? 'and m.id < $3' : ''} order by m.id desc limit $2) x order by id`,
        before != null ? [id, n, Number(before) || 0] : [id, n],
      ));
    }
    if (rows.length) await this.#delivered(id, [user.id], Number(rows[rows.length - 1].id));
    return { messages: rows.map((r) => message(r, this.cipher)), more: rows.length === n };
  }

  async send(user, { conversationId, text, attachment, clientId, replyTo, mentions }) {
    const id = convId(conversationId);
    const conv = await this.#membership(user.id, id);
    const body = String(text ?? '').trim().slice(0, MAX_TEXT);
    const media = attachment?.type === 'media';
    let att = media ? null : cleanAttachment(attachment);
    if (!body && !att && !media) throw fail(422, 'Write something first', 'empty');
    await this.#canWrite(user, id, conv);
    if (att?.type === 'folder') await this.sharing.role(user, att.ownerId, att.folderId); // must be able to see it
    const cid = str(clientId, 64);
    // Only to a message in the same chat that is still there.
    let reply = null;
    if (replyTo != null && replyTo !== '') {
      const rid = Number(replyTo);
      const { rows } = Number.isSafeInteger(rid) && rid > 0
        ? await this.db.query(`select id from messages where id = $1 and conversation_id = $2 and kind <> 'system' and deleted_at is null`, [rid, id])
        : { rows: [] };
      if (!rows.length) throw fail(422, 'That message is no longer there to reply to', 'bad_reply');
      reply = rid;
    }
    // @mentions: only other members of a group, and only people named in the text.
    let tagged = [];
    if (conv.kind === 'group' && Array.isArray(mentions) && mentions.length && body.includes('@')) {
      const asked = [...new Set(mentions.map((m) => String(m).toLowerCase()))].filter((m) => /^[0-9a-f-]{36}$/.test(m) && m !== user.id);
      if (asked.length) {
        const members = new Set(await this.#memberIds(id));
        tagged = asked.filter((m) => members.has(m)).slice(0, MAX_MENTIONS);
      }
    }
    const { message: msg, fresh } = await this.db.tx(async (c) => {
      let ids = [];
      if (media) {
        // A retry of a media message that already went out: the files are taken.
        if (cid) {
          const { rows } = await c.query(`select 1 from messages where sender_id = $1 and client_id = $2`, [user.id, cid]);
          if (rows.length) return this.#post(c, id, user.id, { clientId: cid });
        }
        const claimed = await this.media.claim(c, user, id, attachment.items);
        ids = claimed.ids;
        att = { type: 'media', items: claimed.items };
      }
      const out = await this.#post(c, id, user.id, { kind: att ? att.type : 'text', text: body, attachment: att, clientId: cid, replyTo: reply, mentions: tagged });
      if (out.fresh) await this.media.attach(c, ids, Number(out.message.id));
      return out;
    });
    if (fresh) {
      await this.#announce(id, msg);
      // Apps open right now get it at once.
      const online = (await this.#memberIds(id)).filter((m) => m !== user.id && this.hub.online(m));
      await this.#delivered(id, online, Number(msg.id), false);
      // Also tells the others that the sender has read everything before it.
      await this.#receipts(id);
      await this.#notify(conv, user, body, att, tagged);
      const link = att ? null : firstLink(body);
      if (link) this.#preview(id, Number(msg.id), link);
    }
    return { message: msg };
  }

  /**
   * Who `user` would call in this chat: calls are for one-to-one chats between
   * friends, and never ring someone who blocked the caller.
   */
  async callPeer(user, conversationId) {
    const id = convId(conversationId);
    const conv = await this.#membership(user.id, id);
    // A group call rings everyone else in the group.
    if (conv.kind === 'group') return { conversationId: id, group: true, memberIds: await this.#memberIds(id) };
    if (conv.kind !== 'direct') throw fail(422, 'Calls are for one-to-one chats and groups', 'not_direct');
    await this.#canWrite(user, id, conv);
    const [peer] = (await this.#memberIds(id)).filter((m) => m !== user.id);
    const { rows } = await this.db.query(`select 1 from blocks where user_id = $1 and blocked_id = $2`, [peer, user.id]);
    return { conversationId: id, peerId: peer, blocked: rows.length > 0 };
  }

  /** Writes a finished call into the chat, from the caller, like a message. */
  async logCall(conversationId, callerId, attachment, text) {
    const { message: msg } = await this.db.tx((c) => this.#post(c, conversationId, callerId, { kind: 'call', text, attachment }));
    await this.#announce(conversationId, msg);
    await this.#receipts(conversationId);
    return msg;
  }

  /** In a one-to-one chat you can only write (or react) while you are still friends. */
  async #canWrite(user, id, conv) {
    if (conv.kind !== 'direct') return;
    const others = (await this.#memberIds(id)).filter((m) => m !== user.id);
    if (others.length !== 1 || !(await this.social.areFriends(user.id, others[0]))) {
      throw fail(403, 'You can only message friends', 'not_friends');
    }
  }

  /** Receives a photo, video or GIF file for this chat, before it is sent. */
  async upload(user, { conversationId }, stream, length) {
    const id = convId(conversationId);
    const conv = await this.#membership(user.id, id);
    await this.#canWrite(user, id, conv);
    return { media: await this.media.upload(user, id, stream, length) };
  }

  /**
   * Adds, changes or removes your reaction. Sending the emoji you already
   * picked takes it away; an empty one too.
   */
  async react(user, { messageId, emoji }) {
    const mid = Number(messageId) || 0;
    const { rows } = await this.db.query(
      `select m.conversation_id, m.sender_id, m.kind, m.body, m.deleted_at from messages m where m.id = $1`,
      [mid],
    );
    if (!rows.length) throw fail(404, 'Message not found', 'not_found');
    const m = rows[0];
    const conv = await this.#membership(user.id, m.conversation_id);
    if (m.kind === 'system' || m.deleted_at) throw fail(422, 'You cannot react to that message', 'bad_message');
    await this.#canWrite(user, m.conversation_id, conv);
    const e = emoji == null || emoji === '' ? null : String(emoji);
    if (e != null && !isEmoji(e)) throw fail(422, 'Pick an emoji', 'bad_emoji');
    let added = false;
    await this.db.tx(async (c) => {
      const { rows: mine } = await c.query(`delete from message_reactions where message_id = $1 and user_id = $2 returning emoji`, [mid, user.id]);
      if (e != null && mine[0]?.emoji !== e) {
        await c.query(`insert into message_reactions (message_id, user_id, emoji) values ($1, $2, $3)`, [mid, user.id, e]);
        added = true;
      }
    });
    const { rows: out } = await this.db.query(`select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id where m.id = $1`, [mid]);
    const msg = message(out[0], this.cipher);
    await this.#announce(m.conversation_id, msg);
    if (added && m.sender_id && m.sender_id !== user.id && this.social.push?.enabled) {
      const { rows: blocked } = await this.db.query(`select 1 from blocks where user_id = $1 and blocked_id = $2`, [m.sender_id, user.id]);
      if (!blocked.length) {
        const body = this.cipher.openText(m.body, m.conversation_id) ?? '';
        const what = body ? `“${body.length > 60 ? `${body.slice(0, 60)}…` : body}”` : 'your message';
        this.social.push.notify([m.sender_id], {
          title: displayName(user),
          body: `Reacted ${e} to ${what}`,
          data: { type: 'message', conversationId: m.conversation_id },
        });
      }
    }
    return { message: msg };
  }

  /** Phone notification for everyone else in the chat, except people who blocked the sender. */
  async #notify(conv, sender, body, att, mentioned = []) {
    if (!this.social.push?.enabled) return;
    const { rows } = await this.db.query(
      `select cm.user_id from conversation_members cm
       where cm.conversation_id = $1 and cm.user_id != $2
         and not exists (select 1 from blocks b where b.user_id = cm.user_id and b.blocked_id = $2)`,
      [conv.id, sender.id],
    );
    if (!rows.length) return;
    const name = displayName(sender);
    const what = att ? (att.type === 'media' ? mediaSummary(att.items, body) : att.type === 'post' ? 'Sent a post' : `Sent a folder: ${att.name}`) : body;
    const data = { type: 'message', conversationId: conv.id };
    const ids = rows.map((r) => r.user_id);
    const tagged = new Set(mentioned);
    const rest = ids.filter((u) => !tagged.has(u));
    if (rest.length) {
      this.social.push.notify(
        rest,
        conv.kind === 'group' ? { title: conv.title || 'Group chat', body: `${name}: ${what}`, data } : { title: name, body: what, data },
      );
    }
    const mentionedIds = ids.filter((u) => tagged.has(u));
    if (mentionedIds.length) {
      this.social.push.notify(mentionedIds, { title: `${name} mentioned you`, body: `${conv.title || 'Group chat'}: ${what}`, data });
    }
  }

  /**
   * "Someone is writing": tells the other members' open apps, nothing is
   * stored. Clients send it every few seconds while typing and hide the
   * bubble if it stops coming.
   */
  async typing(user, { conversationId }) {
    const id = convId(conversationId);
    await this.#membership(user.id, id);
    const { rows } = await this.db.query(
      `select cm.user_id from conversation_members cm
       where cm.conversation_id = $1 and cm.user_id != $2
         and not exists (select 1 from blocks b where (b.user_id = cm.user_id and b.blocked_id = $2) or (b.user_id = $2 and b.blocked_id = cm.user_id))`,
      [id, user.id],
    );
    this.hub.send(
      rows.map((r) => r.user_id),
      'typing',
      { conversationId: id, user: { id: user.id, name: user.name ?? null, username: user.username ?? null, avatar: avatarPath(user.id, user.avatar_v) } },
    );
    return { ok: true };
  }

  async read(user, { conversationId, messageId }) {
    const id = convId(conversationId);
    await this.#membership(user.id, id);
    const { rows } = await this.db.query(
      `update conversation_members set last_read_id = $3, last_delivered_id = greatest(last_delivered_id, $3)
       where conversation_id = $1 and user_id = $2 and last_read_id < $3 returning user_id`,
      [id, user.id, Number(messageId) || 0],
    );
    this.hub.send([user.id], 'read', { conversationId: id });
    if (rows.length) await this.#receipts(id);
    return { ok: true };
  }

  /** Deletes one of your own messages for everyone. */
  /**
   * Encrypts messages and files stored before the key was set, a batch at a
   * time. Safe to run again, and alongside the server. Returns the counts.
   */
  async encryptExisting({ batch = 200 } = {}) {
    if (!this.cipher.on) return { messages: 0, pieces: 0 };
    let messages = 0;
    for (;;) {
      const { rows } = await this.db.query(
        `select id, conversation_id, body, attachment, preview from messages
         where (body <> '' and body not like 'enc1:%')
            or (attachment is not null and jsonb_typeof(attachment) <> 'string')
            or (preview is not null and jsonb_typeof(preview) <> 'string')
         order by id limit $1`,
        [batch],
      );
      if (!rows.length) break;
      for (const r of rows) {
        const c = r.conversation_id;
        // Only what is still plain: a preview may have been added (encrypted) meanwhile.
        await this.db.query(
          `update messages set
             body = case when body = $2 then $3 else body end,
             attachment = case when jsonb_typeof(attachment) = 'string' then attachment else $4::jsonb end,
             preview = case when preview is null or jsonb_typeof(preview) = 'string' then preview else $5::jsonb end
           where id = $1`,
          [
            r.id,
            r.body,
            r.body && !r.body.startsWith('enc1:') ? this.cipher.text(r.body, c) : r.body,
            r.attachment == null ? null : typeof r.attachment === 'string' ? JSON.stringify(r.attachment) : this.cipher.json(r.attachment, c),
            r.preview == null ? null : typeof r.preview === 'string' ? JSON.stringify(r.preview) : this.cipher.json(r.preview, c),
          ],
        );
        messages++;
      }
    }
    const pieces = await this.media.encryptExisting({ batch: 16 });
    return { messages, pieces };
  }

  async deleteMessage(user, { messageId }) {
    const { rows } = await this.db.query(
      `update messages set deleted_at = now(), body = '', attachment = null, preview = null
       where id = $1 and sender_id = $2 and kind != 'system' and deleted_at is null returning conversation_id`,
      [Number(messageId) || 0, user.id],
    );
    if (!rows.length) throw fail(404, 'Message not found', 'not_found');
    // Its photos and videos are gone for everyone, and so are its reactions.
    await this.db.query(`delete from chat_media where message_id = $1`, [Number(messageId)]);
    await this.db.query(`delete from message_reactions where message_id = $1`, [Number(messageId)]);
    const { rows: out } = await this.db.query(`select ${MESSAGE_COLS} from messages m left join users s on s.id = m.sender_id where m.id = $1`, [Number(messageId)]);
    await this.#announce(rows[0].conversation_id, message(out[0], this.cipher));
    return { ok: true };
  }

  async #admin(user, conversationId) {
    const id = convId(conversationId);
    const conv = await this.#membership(user.id, id);
    if (conv.kind !== 'group') throw fail(422, 'Only group chats have members to manage', 'not_group');
    if (conv.role !== 'admin') throw fail(403, 'Only group admins can do that', 'not_admin');
    return id;
  }

  async #changed(id, actor, text, extra = []) {
    const msg = await this.db.tx((c) => this.#system(c, id, actor, text));
    await this.#announce(id, msg);
    const members = await this.#memberIds(id);
    this.hub.send([...members, ...extra], 'conversation', { conversationId: id });
  }

  async rename(user, { conversationId, title }) {
    const id = await this.#admin(user, conversationId);
    const name = cleanTitle(title);
    await this.db.query(`update conversations set title = $2 where id = $1`, [id, name]);
    await this.#changed(id, user, name ? `${displayName(user)} renamed the group to "${name}"` : `${displayName(user)} removed the group name`);
    return { conversation: await this.#summary(user.id, id) };
  }

  /** A new group photo (admins only, like the name): a JPEG, PNG or WebP sent as base64. */
  async setGroupPhoto(user, { conversationId, image }) {
    const id = await this.#admin(user, conversationId);
    const { mime, data } = readPhoto(image);
    await this.db.tx(async (c) => {
      await c.query(
        `insert into conversation_photos (conversation_id, mime, data) values ($1, $2, $3)
         on conflict (conversation_id) do update set mime = excluded.mime, data = excluded.data`,
        [id, mime, data],
      );
      await c.query(`update conversations set photo_v = coalesce(photo_v, 0) + 1 where id = $1`, [id]);
    });
    await this.#changed(id, user, `${displayName(user)} changed the group photo`);
    return { conversation: await this.#summary(user.id, id) };
  }

  async removeGroupPhoto(user, { conversationId }) {
    const id = await this.#admin(user, conversationId);
    const { rowCount } = await this.db.query(`delete from conversation_photos where conversation_id = $1`, [id]);
    await this.db.query(`update conversations set photo_v = null where id = $1`, [id]);
    if (rowCount) await this.#changed(id, user, `${displayName(user)} removed the group photo`);
    return { conversation: await this.#summary(user.id, id) };
  }

  /** The stored photo of a group, or null. */
  async groupPhoto(id) {
    if (!/^[0-9a-f-]{36}$/i.test(String(id))) return null;
    const { rows } = await this.db.query(`select mime, data from conversation_photos where conversation_id = $1`, [id]);
    return rows[0] ?? null;
  }

  async addMembers(user, { conversationId, userIds }) {
    const id = await this.#admin(user, conversationId);
    const current = new Set(await this.#memberIds(id));
    const ids = [...new Set((Array.isArray(userIds) ? userIds : []).map(userId))].filter((i) => !current.has(i));
    if (!ids.length) return { conversation: await this.#summary(user.id, id) };
    if (current.size + ids.length > MAX_GROUP) throw fail(422, `A group can have at most ${MAX_GROUP} people`, 'too_many');
    for (const i of ids) if (!(await this.social.areFriends(user.id, i))) throw fail(403, 'You can only add friends', 'not_friends');
    await this.db.query(
      `insert into conversation_members (conversation_id, user_id) select $1, u from unnest($2::uuid[]) as u on conflict do nothing`,
      [id, ids],
    );
    const { rows } = await this.db.query(`select name, username from users where id = any($1)`, [ids]);
    await this.#changed(id, user, `${displayName(user)} added ${rows.map(displayName).join(', ')}`);
    return { conversation: await this.#summary(user.id, id) };
  }

  async removeMember(user, { conversationId, userId: who }) {
    const id = await this.#admin(user, conversationId);
    const other = userId(who);
    if (other === user.id) throw fail(422, 'Use Leave instead', 'self');
    const { rows } = await this.db.query(
      `delete from conversation_members cm using users u
       where cm.conversation_id = $1 and cm.user_id = $2 and u.id = cm.user_id returning u.name, u.username`,
      [id, other],
    );
    if (!rows.length) throw fail(404, 'They are not in this group', 'not_found');
    await this.#changed(id, user, `${displayName(user)} removed ${displayName(rows[0])}`, [other]);
    return { conversation: await this.#summary(user.id, id) };
  }

  async leave(user, { conversationId }) {
    const id = convId(conversationId);
    const conv = await this.#membership(user.id, id);
    if (conv.kind !== 'group') throw fail(422, 'You can only leave group chats', 'not_group');
    const left = await this.db.tx(async (c) => {
      await c.query(`delete from conversation_members where conversation_id = $1 and user_id = $2`, [id, user.id]);
      const { rows } = await c.query(
        `select user_id, role from conversation_members where conversation_id = $1 order by joined_at, user_id`,
        [id],
      );
      if (!rows.length) {
        await c.query(`delete from conversations where id = $1`, [id]);
        return false;
      }
      // Someone has to be able to manage the group.
      if (!rows.some((r) => r.role === 'admin')) {
        await c.query(`update conversation_members set role = 'admin' where conversation_id = $1 and user_id = $2`, [id, rows[0].user_id]);
      }
      return true;
    });
    if (left) await this.#changed(id, user, `${displayName(user)} left`, [user.id]);
    else this.hub.send([user.id], 'conversation', { conversationId: id });
    return { ok: true };
  }
}
