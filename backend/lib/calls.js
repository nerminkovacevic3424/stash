import { randomUUID } from 'node:crypto';
import { fail } from './accounts.js';
import { displayName } from './social.js';

/**
 * One-to-one voice and video calls.
 *
 * The server only rings, answers and hangs up, and passes the two apps'
 * connection details (WebRTC offer, answer and network candidates) between
 * them over the live event stream. The sound and picture go straight between
 * the two devices; when a network does not allow that, they go through
 * Cloudflare's relay (TURN), never through this server.
 *
 * Relay needs CLOUDFLARE_TURN_KEY_ID and CLOUDFLARE_TURN_KEY_TOKEN (Cloudflare
 * dashboard → Realtime → TURN Server → Create). Without them calls still work
 * on most networks, using Cloudflare's free STUN only.
 *
 * Calls live in memory: the backend runs as one instance, and a call that is
 * cut by a restart simply ends.
 */
export const RING_MS = 45_000;
const MAX_CALL_MS = 4 * 60 * 60_000;
const MAX_SIGNAL = 64 * 1024;
const STUN = [{ urls: ['stun:stun.cloudflare.com:3478', 'stun:stun.cloudflare.com:443'] }];

export class Calls {
  #calls = new Map(); // id -> call

  constructor(hub, chat, social, { keyId = process.env.CLOUDFLARE_TURN_KEY_ID, keyToken = process.env.CLOUDFLARE_TURN_KEY_TOKEN, fetchImpl = globalThis.fetch, ringMs = RING_MS } = {}) {
    this.hub = hub;
    this.chat = chat;
    this.social = social;
    this.keyId = keyId?.trim() || null;
    this.keyToken = keyToken?.trim() || null;
    this.fetch = fetchImpl;
    this.ringMs = ringMs;
  }

  get relay() {
    return Boolean(this.keyId && this.keyToken);
  }

  /** Network servers for one call: Cloudflare STUN, plus short-lived relay logins when set up. */
  async iceServers() {
    if (!this.relay) return STUN;
    try {
      const res = await this.fetch(`https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(this.keyId)}/credentials/generate-ice-servers`, {
        method: 'POST',
        headers: { authorization: `Bearer ${this.keyToken}`, 'content-type': 'application/json' },
        body: JSON.stringify({ ttl: 6 * 60 * 60 }),
        signal: AbortSignal.timeout(5000),
      });
      if (!res.ok) throw new Error(`status ${res.status}`);
      const j = await res.json();
      if (!Array.isArray(j.iceServers) || !j.iceServers.length) throw new Error('no iceServers');
      return j.iceServers;
    } catch (err) {
      console.error('turn credentials failed:', err.message);
      return STUN;
    }
  }

  #public(call) {
    return {
      id: call.id,
      conversationId: call.conversationId,
      callerId: call.callerId,
      calleeId: call.calleeId,
      video: call.video,
      state: call.state,
      caller: call.caller,
      startedAt: call.answeredAt ? new Date(call.answeredAt).toISOString() : null,
    };
  }

  #busy(userId) {
    for (const c of this.#calls.values()) if (c.callerId === userId || c.calleeId === userId) return c;
    return null;
  }

  #get(user, callId) {
    const call = this.#calls.get(String(callId ?? ''));
    if (!call || (call.callerId !== user.id && call.calleeId !== user.id)) throw fail(404, 'This call has ended', 'call_ended');
    return call;
  }

  #emit(call, type, extra = {}) {
    this.hub.send([call.callerId, call.calleeId], 'call', { type, call: this.#public(call), ...extra });
  }

  async start(user, { conversationId, video }) {
    const { conversationId: id, peerId, blocked } = await this.chat.callPeer(user, conversationId);
    if (this.#busy(user.id)) throw fail(409, 'You are already in a call', 'in_call');
    const call = {
      id: randomUUID(),
      conversationId: id,
      callerId: user.id,
      calleeId: peerId,
      video: Boolean(video),
      state: 'ringing',
      createdAt: Date.now(),
      answeredAt: null,
      device: null,
      caller: { id: user.id, name: user.name || null, username: user.username ?? null },
    };
    // Someone already on another call, or who blocked the caller, gets a
    // missed call instead of a ring (the caller hears "busy" either way).
    if (blocked || this.#busy(peerId)) {
      if (!blocked) await this.#log(call, 'missed');
      throw fail(409, 'They are on another call', 'busy');
    }
    this.#calls.set(call.id, call);
    call.timer = setTimeout(() => this.#finish(call, 'missed').catch(() => {}), this.ringMs);
    call.timer.unref?.();
    this.#emit(call, 'ring');
    this.social?.push?.notify([peerId], {
      title: displayName(user),
      body: call.video ? 'Incoming video call' : 'Incoming voice call',
      data: { type: 'call', callId: call.id, conversationId: id, video: call.video ? '1' : '0' },
    });
    return { call: this.#public(call), iceServers: await this.iceServers() };
  }

  /** The call ringing or going on for this account, for an app opened from the notification. */
  current(user) {
    const call = this.#busy(user.id);
    return { call: call ? this.#public(call) : null };
  }

  async answer(user, { callId, device }) {
    const call = this.#get(user, callId);
    if (call.calleeId !== user.id) throw fail(403, 'Only the person called can answer', 'not_callee');
    if (call.state !== 'ringing') throw fail(409, 'This call was already answered', 'answered');
    clearTimeout(call.timer);
    call.state = 'active';
    call.answeredAt = Date.now();
    call.device = String(device ?? '').slice(0, 64) || null;
    call.timer = setTimeout(() => this.#finish(call, 'ended').catch(() => {}), MAX_CALL_MS);
    call.timer.unref?.();
    // Every device hears this; the callee's other devices stop ringing.
    this.#emit(call, 'answered', { device: call.device });
    return { call: this.#public(call), iceServers: await this.iceServers() };
  }

  async decline(user, { callId }) {
    const call = this.#get(user, callId);
    if (call.state !== 'ringing' || call.calleeId !== user.id) return this.end(user, { callId });
    await this.#finish(call, 'declined');
    return { ok: true };
  }

  async end(user, { callId }) {
    const call = this.#calls.get(String(callId ?? ''));
    if (!call || (call.callerId !== user.id && call.calleeId !== user.id)) return { ok: true };
    // Hanging up before the other side answered is a missed call for them.
    await this.#finish(call, call.state === 'ringing' ? 'missed' : 'ended');
    return { ok: true };
  }

  /** Passes WebRTC details (offer, answer, candidates, camera on/off) to the other side. */
  signal(user, { callId, data }) {
    const call = this.#get(user, callId);
    if (call.state !== 'active') throw fail(409, 'The call is not connected', 'not_active');
    const text = JSON.stringify(data ?? null);
    if (text.length > MAX_SIGNAL) throw fail(413, 'Too much call data', 'too_large');
    const to = call.callerId === user.id ? call.calleeId : call.callerId;
    this.hub.send([to], 'call', { type: 'signal', call: this.#public(call), data });
    return { ok: true };
  }

  async #finish(call, status) {
    if (!this.#calls.has(call.id)) return;
    this.#calls.delete(call.id);
    clearTimeout(call.timer);
    const seconds = call.answeredAt ? Math.round((Date.now() - call.answeredAt) / 1000) : 0;
    call.state = 'ended';
    this.#emit(call, 'end', { status, seconds });
    await this.#log(call, status, seconds);
    if (status === 'missed') {
      this.social?.push?.notify([call.calleeId], {
        title: displayName(call.caller),
        body: call.video ? 'Missed video call' : 'Missed voice call',
        data: { type: 'message', conversationId: call.conversationId },
      });
    }
  }

  async #log(call, status, seconds = 0) {
    const what = call.video ? 'video call' : 'voice call';
    const text =
      status === 'ended' ? `${cap(what)} · ${duration(seconds)}` : status === 'declined' ? `Declined ${what}` : `Missed ${what}`;
    try {
      await this.chat.logCall(call.conversationId, call.callerId, { type: 'call', video: call.video, status, seconds }, text);
    } catch (err) {
      console.error('call log failed:', err.message);
    }
  }

  /** Ends every call (tests and shutdown). */
  closeAll() {
    for (const c of this.#calls.values()) clearTimeout(c.timer);
    this.#calls.clear();
  }
}

const cap = (s) => s[0].toUpperCase() + s.slice(1);
export function duration(s) {
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${sec}` : `${m}:${sec}`;
}
