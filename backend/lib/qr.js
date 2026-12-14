import { randomBytes } from 'node:crypto';
import { hashToken } from './passwords.js';
import { fail } from './accounts.js';

const MINUTES = 3;
const gone = () => fail(404, 'This code has expired. Refresh the page on the computer and scan the new code.', 'qr_gone');
const qrId = (v) => {
  const id = String(v ?? '');
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) throw gone();
  return id;
};

/** "Chrome on Windows" from a browser's user agent, for the phone to show before approving. */
export function describeAgent(ua) {
  const s = String(ua ?? '');
  const browser = /Edg\//.test(s) ? 'Edge' : /OPR\/|Opera/.test(s) ? 'Opera' : /Firefox\//.test(s) ? 'Firefox'
    : /Chrome\//.test(s) ? 'Chrome' : /Safari\//.test(s) ? 'Safari' : 'A browser';
  const os = /Windows/.test(s) ? 'Windows' : /Android/.test(s) ? 'Android' : /iPhone|iPad/.test(s) ? 'iOS'
    : /Mac OS X|Macintosh/.test(s) ? 'Mac' : /CrOS/.test(s) ? 'ChromeOS' : /Linux/.test(s) ? 'Linux' : '';
  return os ? `${browser} on ${os}` : browser;
}

/**
 * Signing in on a computer with the phone. The website asks for a code and
 * keeps its secret; the QR shows only the id. The signed-in phone scans it
 * and approves, and the website's next poll (with the secret) gets a session.
 * Codes last a few minutes and work once.
 */
export class QrLogin {
  constructor(db, accounts) {
    this.db = db;
    this.accounts = accounts;
  }

  async start(userAgent) {
    await this.db.query(`delete from qr_logins where expires_at < now() - interval '10 minutes'`);
    const id = randomBytes(15).toString('base64url');
    const secret = randomBytes(32).toString('base64url');
    await this.db.query(
      `insert into qr_logins (id, secret_hash, user_agent, expires_at) values ($1, $2, $3, now() + make_interval(mins => $4))`,
      [id, hashToken(secret), String(userAgent ?? '').slice(0, 300) || null, MINUTES],
    );
    return { id, secret, expiresIn: MINUTES * 60 };
  }

  /** The website asks whether the phone approved yet. */
  async poll({ id, secret }) {
    const qid = qrId(id);
    const hash = hashToken(String(secret ?? ''));
    // Taking the row out makes the approval work only once.
    const { rows: done } = await this.db.query(
      `delete from qr_logins where id = $1 and secret_hash = $2 and user_id is not null and expires_at > now() returning user_id, user_agent`,
      [qid, hash],
    );
    if (done.length) return { status: 'approved', ...(await this.accounts.sessionFor(done[0].user_id, done[0].user_agent)) };
    const { rows } = await this.db.query(
      `select scanned_at, expires_at > now() as live from qr_logins where id = $1 and secret_hash = $2`,
      [qid, hash],
    );
    if (!rows.length || !rows[0].live) return { status: 'expired' };
    return { status: rows[0].scanned_at ? 'scanned' : 'waiting' };
  }

  async #pending(id) {
    const { rows } = await this.db.query(
      `select * from qr_logins where id = $1 and user_id is null and expires_at > now()`,
      [qrId(id)],
    );
    if (!rows.length) throw gone();
    return rows[0];
  }

  /** The phone scanned the code: what is asking to sign in. */
  async scan(user, { id }) {
    const row = await this.#pending(id);
    await this.db.query(`update qr_logins set scanned_at = now() where id = $1`, [row.id]);
    return { device: describeAgent(row.user_agent), createdAt: row.created_at };
  }

  async approve(user, { id }) {
    const { rows } = await this.db.query(
      `update qr_logins set user_id = $2 where id = $1 and user_id is null and expires_at > now() returning id`,
      [qrId(id), user.id],
    );
    if (!rows.length) throw gone();
    return { ok: true };
  }

  async cancel(user, { id }) {
    await this.db.query(`delete from qr_logins where id = $1 and user_id is null`, [qrId(id)]);
    return { ok: true };
  }
}
