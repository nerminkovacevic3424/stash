import { createSign } from 'node:crypto';

/**
 * Phone notifications through Firebase Cloud Messaging (HTTP v1).
 *
 * Needs FIREBASE_SERVICE_ACCOUNT: the service account key JSON from the
 * Firebase console (Project settings → Service accounts → Generate new
 * private key), as is or base64-encoded. Without it nothing is sent and the
 * rest of the app works as before.
 */
export class Push {
  constructor(db, { serviceAccount = process.env.FIREBASE_SERVICE_ACCOUNT, fetchImpl = globalThis.fetch } = {}) {
    this.db = db;
    this.fetch = fetchImpl;
    this.account = parseAccount(serviceAccount);
    this.token = null; // { value, expires }
  }

  get enabled() {
    return this.account != null;
  }

  /** Remembers a phone's FCM token for this account (moving it from another account if needed). */
  async register(user, { token, platform }) {
    const t = String(token ?? '').trim();
    if (!t || t.length > 4096) return { ok: false };
    await this.db.query(
      `insert into push_tokens (token, user_id, platform) values ($1, $2, $3)
       on conflict (token) do update set user_id = excluded.user_id, platform = excluded.platform, updated_at = now()`,
      [t, user.id, String(platform ?? 'android').slice(0, 16)],
    );
    return { ok: true, enabled: this.enabled };
  }

  /** Called on sign-out from that phone. */
  async unregister(user, { token }) {
    await this.db.query(`delete from push_tokens where token = $1 and user_id = $2`, [String(token ?? ''), user.id]);
    return { ok: true };
  }

  /**
   * Sends one notification to every phone of these accounts. Never throws and
   * never waits for the sending: a chat message must not fail because a phone
   * could not be reached.
   */
  notify(userIds, note) {
    if (!this.enabled || !userIds?.length) return;
    this.#send(userIds, note).catch((err) => console.error('push failed:', err.message));
  }

  async #send(userIds, { title, body, data = {} }) {
    const { rows } = await this.db.query(`select token from push_tokens where user_id = any($1::uuid[])`, [userIds]);
    if (!rows.length) return;
    const access = await this.#accessToken();
    const url = `https://fcm.googleapis.com/v1/projects/${this.account.project_id}/messages:send`;
    const strData = Object.fromEntries(Object.entries(data).map(([k, v]) => [k, String(v ?? '')]));
    await Promise.all(
      rows.map(async ({ token }) => {
        const res = await this.fetch(url, {
          method: 'POST',
          headers: { authorization: `Bearer ${access}`, 'content-type': 'application/json' },
          body: JSON.stringify({
            message: {
              token,
              notification: { title: clip(title, 100), body: clip(body, 240) },
              data: strData,
              android: {
                priority: 'high',
                // Messages from one chat replace each other instead of piling up.
                notification: { channel_id: 'messages', tag: strData.conversationId || strData.type || 'swoopsy' },
              },
            },
          }),
        });
        if (res.ok) return;
        const text = await res.text().catch(() => '');
        // The app was uninstalled or the token rotated: forget it.
        if (res.status === 404 || /UNREGISTERED|INVALID_ARGUMENT.*token/i.test(text)) {
          await this.db.query(`delete from push_tokens where token = $1`, [token]);
        } else {
          console.error(`push ${res.status}: ${text.slice(0, 200)}`);
        }
      }),
    );
  }

  /** OAuth access token for FCM, from a JWT signed with the service account key. Cached ~55 minutes. */
  async #accessToken() {
    if (this.token && this.token.expires > Date.now()) return this.token.value;
    const now = Math.floor(Date.now() / 1000);
    const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
    const unsigned = `${b64({ alg: 'RS256', typ: 'JWT' })}.${b64({
      iss: this.account.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: 'https://oauth2.googleapis.com/token',
      iat: now,
      exp: now + 3600,
    })}`;
    const signature = createSign('RSA-SHA256').update(unsigned).sign(this.account.private_key, 'base64url');
    const res = await this.fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${unsigned}.${signature}` }),
    });
    if (!res.ok) throw new Error(`Google sign-in for push failed (${res.status})`);
    const { access_token: value, expires_in: ttl } = await res.json();
    this.token = { value, expires: Date.now() + (Math.min(Number(ttl) || 3600, 3600) - 300) * 1000 };
    return value;
  }
}

const clip = (s, n) => {
  const t = String(s ?? '').replace(/\s+/g, ' ').trim();
  return t.length > n ? `${t.slice(0, n - 1)}…` : t;
};

function parseAccount(raw) {
  if (!raw) return null;
  try {
    const text = raw.trim().startsWith('{') ? raw : Buffer.from(raw, 'base64').toString('utf8');
    const j = JSON.parse(text);
    if (!j.project_id || !j.client_email || !j.private_key) throw new Error('missing fields');
    return j;
  } catch (err) {
    console.error(`FIREBASE_SERVICE_ACCOUNT is not a valid service account key (${err.message}); push is off`);
    return null;
  }
}
