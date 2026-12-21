import { randomUUID } from 'node:crypto';
import { fail } from './accounts.js';
import { displayName } from './social.js';

/**
 * Voice and video calls: one-to-one, and in groups of up to MAX_GROUP_CALL.
 *
 * A group call is a mesh: every two people in it have their own connection,
 * so it needs no media server. Starting one rings everyone else in the group;
 * anyone in the group can join while it goes on, and it ends when the last
 * person leaves (or when one person is left alone after the ringing stops).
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
export const MAX_GROUP_CALL = 6;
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
      group: Boolean(call.group),
      // Group calls: who is in it now.
      participants: call.group ? [...call.participants.keys()] : [call.callerId, call.calleeId],
    };
  }

  #isIn(call, userId) {
    return call.group ? call.participants.has(userId) : call.callerId === userId || call.calleeId === userId;
  }

  #busy(userId) {
    for (const c of this.#calls.values()) if (this.#isIn(c, userId)) return c;
    return null;
  }

  #get(user, callId) {
    const call = this.#calls.get(String(callId ?? ''));
    if (!call || !(this.#isIn(call, user.id) || (call.group && call.memberIds.includes(user.id)))) {
      throw fail(404, 'This call has ended', 'call_ended');
    }
    return call;
  }

  #emit(call, type, extra = {}, to = call.group ? call.memberIds : [call.callerId, call.calleeId]) {
    this.hub.send(to, 'call', { type, call: this.#public(call), ...extra });
  }

  async start(user, { conversationId, video, device }) {
    const target = await this.chat.callPeer(user, conversationId);
    if (this.#busy(user.id)) throw fail(409, 'You are already in a call', 'in_call');
    if (target.group) return this.#startGroup(user, target, video, device);
    const { conversationId: id, peerId, blocked } = target;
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

  async #startGroup(user, { conversationId: id, memberIds }, video, device) {
    // Already going on in this group: join it instead.
    const going = [...this.#calls.values()].find((c) => c.group && c.conversationId === id);
    if (going) return this.answer(user, { callId: going.id, device });
    const call = {
      id: randomUUID(),
      group: true,
      conversationId: id,
      callerId: user.id,
      calleeId: null,
      memberIds,
      video: Boolean(video),
      state: 'active',
      createdAt: Date.now(),
      answeredAt: null,
      participants: new Map([[user.id, String(device ?? '').slice(0, 64) || null]]),
      ringing: new Set(memberIds.filter((m) => m !== user.id && !this.#busy(m))),
      caller: { id: user.id, name: user.name || null, username: user.username ?? null },
    };
    this.#calls.set(call.id, call);
    call.timer = setTimeout(() => this.#finish(call).catch(() => {}), MAX_CALL_MS);
    call.timer.unref?.();
    call.ringTimer = setTimeout(() => this.#stopRinging(call), this.ringMs);
    call.ringTimer.unref?.();
    const ringing = [...call.ringing];
    this.#emit(call, 'ring', {}, ringing);
    this.#emit(call, 'update', {}, memberIds.filter((m) => !call.ringing.has(m)));
    if (ringing.length) {
      this.social?.push?.notify(ringing, {
        title: displayName(user),
        body: call.video ? 'Incoming group video call' : 'Incoming group voice call',
        data: { type: 'call', callId: call.id, conversationId: id, video: call.video ? '1' : '0', group: '1' },
      });
    }
    return { call: this.#public(call), iceServers: await this.iceServers() };
  }

  /** Ringing is over: those who did not pick up stop ringing; alone in it ends the call. */
  #stopRinging(call) {
    if (!this.#calls.has(call.id)) return;
    const left = [...call.ringing];
    call.ringing.clear();
    if (left.length) this.#emit(call, 'ring-end', {}, left);
    if (call.participants.size <= 1) this.#finish(call).catch(() => {});
  }

  /**
   * The call ringing or going on for this account, for an app opened from the
   * notification, and the group calls going on that it could join.
   */
  current(user) {
    let call = this.#busy(user.id);
    call ??= [...this.#calls.values()].find((c) => c.group && c.ringing.has(user.id)) ?? null;
    const groupCalls = [...this.#calls.values()].filter((c) => c.group && c.memberIds.includes(user.id)).map((c) => this.#public(c));
    return { call: call ? this.#public(call) : null, groupCalls };
  }

  async answer(user, { callId, device }) {
    const call = this.#get(user, callId);
    if (call.group) return this.#join(user, call, device);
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

  async #join(user, call, device) {
    // Still in the group? (Also picks up people added since the call started.)
    const { memberIds } = await this.chat.callPeer(user, call.conversationId);
    if (!this.#calls.has(call.id)) throw fail(404, 'This call has ended', 'call_ended');
    if (call.participants.has(user.id)) throw fail(409, 'You are already in this call', 'answered');
    if (this.#busy(user.id)) throw fail(409, 'You are already in a call', 'in_call');
    if (call.participants.size >= MAX_GROUP_CALL) throw fail(409, `A group call can have ${MAX_GROUP_CALL} people`, 'call_full');
    call.memberIds = memberIds;
    const dev = String(device ?? '').slice(0, 64) || null;
    call.participants.set(user.id, dev);
    call.ringing.delete(user.id);
    call.answeredAt ??= Date.now();
    // Everyone hears it: people in the call connect to the newcomer, the
    // newcomer's other devices stop ringing, the rest can show "join".
    this.#emit(call, 'joined', { userId: user.id, device: dev });
    return { call: this.#public(call), iceServers: await this.iceServers() };
  }

  async decline(user, { callId }) {
    const call = this.#get(user, callId);
    if (call.group) {
      if (!call.ringing.delete(user.id)) return this.end(user, { callId });
      this.#emit(call, 'ring-end', {}, [user.id]);
      return { ok: true };
    }
    if (call.state !== 'ringing' || call.calleeId !== user.id) return this.end(user, { callId });
    await this.#finish(call, 'declined');
    return { ok: true };
  }

  async end(user, { callId }) {
    const call = this.#calls.get(String(callId ?? ''));
    if (!call || !this.#isIn(call, user.id)) return { ok: true };
    if (call.group) {
      call.participants.delete(user.id);
      this.#emit(call, 'left', { userId: user.id });
      // Alone with nobody else ringing: nothing to stay for.
      if (call.participants.size === 0 || (call.participants.size === 1 && call.ringing.size === 0)) await this.#finish(call);
      return { ok: true };
    }
    // Hanging up before the other side answered is a missed call for them.
    await this.#finish(call, call.state === 'ringing' ? 'missed' : 'ended');
    return { ok: true };
  }

  /** Passes WebRTC details (offer, answer, candidates, camera on/off) to the other side. */
  signal(user, { callId, to, data }) {
    const call = this.#get(user, callId);
    if (call.state !== 'active' || !this.#isIn(call, user.id)) throw fail(409, 'The call is not connected', 'not_active');
    const text = JSON.stringify(data ?? null);
    if (text.length > MAX_SIGNAL) throw fail(413, 'Too much call data', 'too_large');
    // In a group the app says who it is for; one-to-one it is the other side.
    const peer = call.group ? String(to ?? '') : call.callerId === user.id ? call.calleeId : call.callerId;
    if (call.group && (peer === user.id || !call.participants.has(peer))) throw fail(409, 'They are not in the call', 'not_in_call');
    this.hub.send([peer], 'call', { type: 'signal', call: this.#public(call), from: user.id, data });
    return { ok: true };
  }

  async #finish(call, status = call.answeredAt ? 'ended' : 'missed') {
    if (!this.#calls.has(call.id)) return;
    this.#calls.delete(call.id);
    clearTimeout(call.timer);
    clearTimeout(call.ringTimer);
    const seconds = call.answeredAt ? Math.round((Date.now() - call.answeredAt) / 1000) : 0;
    call.state = 'ended';
    this.#emit(call, 'end', { status, seconds });
    await this.#log(call, status, seconds);
    if (status === 'missed' && !call.group) {
      this.social?.push?.notify([call.calleeId], {
        title: displayName(call.caller),
        body: call.video ? 'Missed video call' : 'Missed voice call',
        data: { type: 'message', conversationId: call.conversationId },
      });
    }
  }

  async #log(call, status, seconds = 0) {
    const what = `${call.group ? 'group ' : ''}${call.video ? 'video call' : 'voice call'}`;
    const text =
      status === 'ended' ? `${cap(what)} · ${duration(seconds)}` : status === 'declined' ? `Declined ${what}` : `Missed ${what}`;
    try {
      const attachment = { type: 'call', video: call.video, status, seconds, ...(call.group ? { group: true } : {}) };
      await this.chat.logCall(call.conversationId, call.callerId, attachment, text);
    } catch (err) {
      console.error('call log failed:', err.message);
    }
  }

  /** Ends every call (tests and shutdown). */
  closeAll() {
    for (const c of this.#calls.values()) {
      clearTimeout(c.timer);
      clearTimeout(c.ringTimer);
    }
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
