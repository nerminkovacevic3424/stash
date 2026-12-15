// Encrypts chat messages and files before they reach the database, with a
// key that lives only in the server's settings (CHAT_ENCRYPTION_KEY), so the
// database and its backups can't be read on their own.
//
// AES-256-GCM: each value gets a fresh random 12-byte nonce, and is tied to
// where it belongs (its chat, or its file and piece), so a stored value can't
// be moved somewhere else and still open.
import crypto from 'node:crypto';

const PREFIX = 'enc1:';
const NONCE = 12;
const TAG = 16;

/** Reads the key: 32 bytes as base64 or hex. Empty means off. */
export function parseKey(v) {
  const s = String(v ?? '').trim();
  if (!s) return null;
  const buf = /^[0-9a-f]{64}$/i.test(s) ? Buffer.from(s, 'hex') : Buffer.from(s, 'base64');
  if (buf.length !== 32) {
    throw new Error('CHAT_ENCRYPTION_KEY must be 32 bytes, written as base64 (44 characters) or hex (64 characters)');
  }
  return buf;
}

export const isSealed = (v) => typeof v === 'string' && v.startsWith(PREFIX);

export class Cipher {
  /** `key` from parseKey, or null to store things as they are. */
  constructor(key) {
    this.key = key;
    this.warned = false;
  }

  get on() {
    return this.key != null;
  }

  #seal(plain, context) {
    const nonce = crypto.randomBytes(NONCE);
    const c = crypto.createCipheriv('aes-256-gcm', this.key, nonce);
    c.setAAD(Buffer.from(context));
    const body = Buffer.concat([c.update(plain), c.final()]);
    return Buffer.concat([nonce, c.getAuthTag(), body]);
  }

  #open(sealed, context) {
    const d = crypto.createDecipheriv('aes-256-gcm', this.key, sealed.subarray(0, NONCE));
    d.setAAD(Buffer.from(context));
    d.setAuthTag(sealed.subarray(NONCE, NONCE + TAG));
    return Buffer.concat([d.update(sealed.subarray(NONCE + TAG)), d.final()]);
  }

  #cannot(why) {
    if (!this.warned) {
      this.warned = true;
      console.error(`chat encryption: ${why}. Check CHAT_ENCRYPTION_KEY.`);
    }
  }

  /** Text for a text column. Empty text stays empty. */
  text(plain, context) {
    if (!this.on || plain == null || plain === '') return plain;
    return PREFIX + this.#seal(Buffer.from(String(plain), 'utf8'), context).toString('base64');
  }

  /** Reads what text() wrote; plain text from before encryption passes through. */
  openText(stored, context) {
    if (!isSealed(stored)) return stored;
    if (!this.on) {
      this.#cannot('stored messages are encrypted but no key is set');
      return null;
    }
    try {
      return this.#open(Buffer.from(stored.slice(PREFIX.length), 'base64'), context).toString('utf8');
    } catch {
      this.#cannot('a stored message could not be decrypted');
      return null;
    }
  }

  /** A value for a jsonb column: the JSON, sealed, as one JSON string. */
  json(value, context) {
    if (!this.on || value == null) return value == null ? null : JSON.stringify(value);
    return JSON.stringify(this.text(JSON.stringify(value), context));
  }

  /** Reads what json() wrote; objects from before encryption pass through. */
  openJson(stored, context) {
    if (!isSealed(stored)) return stored ?? null;
    const t = this.openText(stored, context);
    if (t == null) return null;
    try {
      return JSON.parse(t);
    } catch {
      return null;
    }
  }

  /** A piece of a file. */
  bytes(plain, context) {
    return this.on ? this.#seal(plain, context) : plain;
  }

  openBytes(stored, context) {
    if (!this.on) throw new Error('This file is encrypted and the server has no key');
    return this.#open(stored, context);
  }
}

/** The key from the server's settings; throws on a malformed key so it is caught at start. */
export const cipherFromEnv = (v = process.env.CHAT_ENCRYPTION_KEY) => new Cipher(parseKey(v));
