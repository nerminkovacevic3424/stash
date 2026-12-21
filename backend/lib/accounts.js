import { hashPassword, checkPassword, DUMMY_HASH, newToken, hashToken } from './passwords.js';
import { sendMail, verifyEmail, resetEmail } from './mail.js';

const SESSION_DAYS = 180;
const VERIFY_HOURS = 48;
const RESET_MINUTES = 60;
export const MIN_PASSWORD = 8;

/** An error whose message can be shown to the user as is. */
export const fail = (status, message, code) => Object.assign(new Error(message), { status, code });

export function normalizeEmail(email) {
  const e = String(email ?? '').trim().toLowerCase();
  if (e.length > 254 || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e)) throw fail(422, 'That does not look like an email', 'bad_email');
  return e;
}

function checkNewPassword(password) {
  if (typeof password !== 'string' || password.length < MIN_PASSWORD) {
    throw fail(422, `Use at least ${MIN_PASSWORD} characters`, 'weak_password');
  }
  if (password.length > 200) throw fail(422, 'That password is too long', 'weak_password');
  return password;
}

const cleanName = (name) => String(name ?? '').trim().slice(0, 80);

/** Where a profile photo is served, or null. The version keeps caches fresh. */
export const avatarPath = (id, v) => (v == null ? null : `/v1/avatars/${id}?v=${v}`);

export const MAX_BIO = 160;
const cleanBio = (bio) => String(bio ?? '').replace(/\r/g, '').replace(/\n{3,}/g, '\n\n').trim().slice(0, MAX_BIO);
export const MAX_PHOTO = 600 * 1024;

/** The picture type from its first bytes; anything else is refused. */
function photoType(buf) {
  if (buf.length > 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg';
  if (buf.length > 8 && buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
  if (buf.length > 12 && buf.toString('latin1', 0, 4) === 'RIFF' && buf.toString('latin1', 8, 12) === 'WEBP') return 'image/webp';
  return null;
}

/** A picture sent as base64 (a profile or group photo), checked: { mime, data }. */
export function readPhoto(image) {
  const data = Buffer.from(String(image ?? '').replace(/^data:[^,]*,/, ''), 'base64');
  if (!data.length) throw fail(422, 'Pick a picture first', 'bad_photo');
  if (data.length > MAX_PHOTO) throw fail(413, 'That picture is too big. Try a smaller one.', 'photo_too_big');
  const mime = photoType(data);
  if (!mime) throw fail(422, 'Use a JPEG, PNG or WebP picture', 'bad_photo');
  return { mime, data };
}

export const publicUser = (u) => ({
  id: u.id,
  email: u.email,
  name: u.name,
  username: u.username ?? null,
  bio: u.bio ?? '',
  avatar: avatarPath(u.id, u.avatar_v),
  inviteCode: u.invite_code ?? null,
  emailVerified: u.email_verified_at != null,
  createdAt: u.created_at,
});

/** Where links in emails point: PUBLIC_URL, else the Railway domain. */
export function publicUrl() {
  const explicit = process.env.PUBLIC_URL;
  if (explicit) return explicit.replace(/\/+$/, '');
  if (process.env.RAILWAY_PUBLIC_DOMAIN) return `https://${process.env.RAILWAY_PUBLIC_DOMAIN}`;
  return `http://localhost:${process.env.PORT || 8787}`;
}

export class Accounts {
  /** @param db the object returned by db.connect() */
  constructor(db, { mail = sendMail } = {}) {
    this.db = db;
    this.mail = mail;
  }

  async #startSession(userId, userAgent) {
    const { token, hash } = newToken();
    await this.db.query(
      `insert into sessions (token_hash, user_id, expires_at, user_agent)
       values ($1, $2, now() + make_interval(days => $3), $4)`,
      [hash, userId, SESSION_DAYS, String(userAgent ?? '').slice(0, 200) || null],
    );
    return token;
  }

  async #emailToken(userId, kind, minutes) {
    const { token, hash } = newToken();
    // Only the newest link of each kind works.
    await this.db.query(`delete from email_tokens where user_id = $1 and kind = $2`, [userId, kind]);
    await this.db.query(
      `insert into email_tokens (token_hash, user_id, kind, expires_at) values ($1, $2, $3, now() + make_interval(mins => $4))`,
      [hash, userId, kind, minutes],
    );
    return token;
  }

  async #sendVerification(user) {
    const token = await this.#emailToken(user.id, 'verify', VERIFY_HOURS * 60);
    await this.mail({ to: user.email, ...verifyEmail(user.name, `${publicUrl()}/auth/verify?token=${token}`) });
  }

  /** Mail failures never fail the request: the account works without it. */
  #quietly(promise) {
    promise.catch((err) => console.error('mail:', err.message));
  }

  async register({ name, email, password }, userAgent) {
    email = normalizeEmail(email);
    checkNewPassword(password);
    const hash = await hashPassword(password);
    const { rows } = await this.db.query(
      `insert into users (email, name, password_hash) values ($1, $2, $3)
       on conflict (email) do nothing returning *`,
      [email, cleanName(name), hash],
    );
    if (!rows.length) throw fail(409, 'An account with this email already exists. Sign in instead.', 'email_taken');
    const user = rows[0];
    this.#quietly(this.#sendVerification(user));
    return { token: await this.#startSession(user.id, userAgent), user: publicUser(user) };
  }

  async login({ email, password }, userAgent) {
    email = normalizeEmail(email);
    const { rows } = await this.db.query(`select * from users where email = $1`, [email]);
    const ok = await checkPassword(String(password ?? ''), rows[0]?.password_hash ?? DUMMY_HASH);
    if (!rows.length || !ok) throw fail(401, 'Wrong email or password', 'bad_credentials');
    return { token: await this.#startSession(rows[0].id, userAgent), user: publicUser(rows[0]) };
  }

  /** The signed-in user for a bearer token, or null. Extends the session as it is used. */
  async authenticate(token) {
    if (!token) return null;
    const hash = hashToken(token);
    const { rows } = await this.db.query(
      `select u.*, s.last_used_at from sessions s join users u on u.id = s.user_id
       where s.token_hash = $1 and s.expires_at > now()`,
      [hash],
    );
    if (!rows.length) return null;
    // At most one write a day per device.
    if (Date.now() - new Date(rows[0].last_used_at).getTime() > 86_400_000) {
      await this.db.query(
        `update sessions set last_used_at = now(), expires_at = now() + make_interval(days => $2) where token_hash = $1`,
        [hash, SESSION_DAYS],
      );
    }
    return { ...rows[0], tokenHash: hash };
  }

  me = (user) => publicUser(user);

  async logout(user) {
    await this.db.query(`delete from sessions where token_hash = $1`, [user.tokenHash]);
    return { ok: true };
  }

  /** Name and bio; a field left out keeps its value. */
  async updateProfile(user, { name, bio }) {
    const { rows } = await this.db.query(
      `update users set name = coalesce($2, name), bio = coalesce($3, bio), updated_at = now() where id = $1 returning *`,
      [user.id, name === undefined ? null : cleanName(name), bio === undefined ? null : cleanBio(bio)],
    );
    return { user: publicUser(rows[0]) };
  }

  /** A new profile photo: a JPEG, PNG or WebP picture sent as base64. Apps shrink it first. */
  async setPhoto(user, { image }) {
    const { mime, data } = readPhoto(image);
    const user2 = await this.db.tx(async (c) => {
      await c.query(
        `insert into avatars (user_id, mime, data) values ($1, $2, $3)
         on conflict (user_id) do update set mime = excluded.mime, data = excluded.data`,
        [user.id, mime, data],
      );
      const { rows } = await c.query(
        `update users set avatar_v = coalesce(avatar_v, 0) + 1, updated_at = now() where id = $1 returning *`,
        [user.id],
      );
      return rows[0];
    });
    return { user: publicUser(user2) };
  }

  async removePhoto(user) {
    await this.db.query(`delete from avatars where user_id = $1`, [user.id]);
    const { rows } = await this.db.query(`update users set avatar_v = null, updated_at = now() where id = $1 returning *`, [user.id]);
    return { user: publicUser(rows[0]) };
  }

  /** The stored photo of a user, or null. */
  async photo(id) {
    if (!/^[0-9a-f-]{36}$/i.test(String(id))) return null;
    const { rows } = await this.db.query(`select mime, data from avatars where user_id = $1`, [id]);
    return rows[0] ?? null;
  }

  /** A new session for someone already proven to be `userId` (a scanned sign-in code). */
  async sessionFor(userId, userAgent) {
    const { rows } = await this.db.query(`select * from users where id = $1`, [userId]);
    if (!rows.length) throw fail(404, 'That account no longer exists', 'not_found');
    return { token: await this.#startSession(userId, userAgent), user: publicUser(rows[0]) };
  }

  /** Signs out every other device. */
  async changePassword(user, { current, next }) {
    if (!(await checkPassword(String(current ?? ''), user.password_hash))) {
      throw fail(403, 'Your current password is not right', 'bad_credentials');
    }
    const hash = await hashPassword(checkNewPassword(next));
    await this.db.query(`update users set password_hash = $2, updated_at = now() where id = $1`, [user.id, hash]);
    await this.db.query(`delete from sessions where user_id = $1 and token_hash != $2`, [user.id, user.tokenHash]);
    await this.db.query(`delete from email_tokens where user_id = $1 and kind = 'reset'`, [user.id]);
    return { ok: true };
  }

  async resendVerification(user) {
    if (user.email_verified_at) return { ok: true, alreadyVerified: true };
    await this.#sendVerification(user);
    return { ok: true };
  }

  /** Always answers the same, so it cannot be used to find out who has an account. */
  async forgotPassword({ email }) {
    email = normalizeEmail(email);
    const { rows } = await this.db.query(`select * from users where email = $1`, [email]);
    if (rows.length) {
      const token = await this.#emailToken(rows[0].id, 'reset', RESET_MINUTES);
      this.#quietly(this.mail({ to: email, ...resetEmail(`${publicUrl()}/auth/reset?token=${token}`) }));
    }
    return { ok: true };
  }

  /** Marks a one-time token used and returns its user id, or throws. */
  async #consume(token, kind) {
    const { rows } = await this.db.query(
      `update email_tokens set used_at = now()
       where token_hash = $1 and kind = $2 and used_at is null and expires_at > now()
       returning user_id`,
      [hashToken(token), kind],
    );
    if (!rows.length) {
      throw fail(400, kind === 'reset'
        ? 'This reset link has expired or was already used. Ask for a new one in the app.'
        : 'This link has expired or was already used.', 'bad_token');
    }
    return rows[0].user_id;
  }

  async verifyEmail({ token }) {
    const userId = await this.#consume(token, 'verify');
    await this.db.query(`update users set email_verified_at = coalesce(email_verified_at, now()) where id = $1`, [userId]);
    return { ok: true };
  }

  /** Sets a new password from an emailed link and signs out every device. */
  async resetPassword({ token, password }) {
    checkNewPassword(password);
    const userId = await this.#consume(token, 'reset');
    const hash = await hashPassword(password);
    // Opening the emailed link proves the address too.
    await this.db.query(
      `update users set password_hash = $2, email_verified_at = coalesce(email_verified_at, now()), updated_at = now() where id = $1`,
      [userId, hash],
    );
    await this.db.query(`delete from sessions where user_id = $1`, [userId]);
    return { ok: true };
  }

  /** Removes the account and everything synced to it. Needs the password. */
  async deleteAccount(user, { password }) {
    if (!(await checkPassword(String(password ?? ''), user.password_hash))) {
      throw fail(403, 'That password is not right', 'bad_credentials');
    }
    await this.db.query(`delete from users where id = $1`, [user.id]);
    return { ok: true };
  }
}
