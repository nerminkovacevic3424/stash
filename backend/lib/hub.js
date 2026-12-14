/**
 * Live updates to signed-in devices over server-sent events.
 *
 * Each open app keeps one GET /v1/events request open; the server writes a
 * small event when something it shows changed (a message arrived, a friend
 * request, a shared folder changed). The event says what changed, and the app
 * fetches the details with the normal API, so a missed event is never more
 * than a delay: apps also refresh when they come back to the foreground.
 *
 * Connections live in this process's memory, so this works while the backend
 * runs as one instance (as it does on Railway). Several instances would need
 * a shared channel such as Postgres LISTEN/NOTIFY.
 */
export const MAX_STREAMS_PER_USER = 10;
const HEARTBEAT_MS = 25_000;

export class Hub {
  #streams = new Map(); // userId -> Set<ServerResponse>

  /** Starts an event stream on `res` for `userId`. Returns false if the user has too many open. */
  open(userId, req, res, headers = {}) {
    const set = this.#streams.get(userId) ?? new Set();
    if (set.size >= MAX_STREAMS_PER_USER) return false;
    res.writeHead(200, {
      ...headers,
      'content-type': 'text/event-stream; charset=utf-8',
      'cache-control': 'no-cache, no-transform',
      connection: 'keep-alive',
      'x-accel-buffering': 'no',
    });
    // retry: how long a browser-style client waits before reconnecting.
    res.write(`retry: 5000\nevent: hello\ndata: {}\n\n`);
    set.add(res);
    this.#streams.set(userId, set);
    const beat = setInterval(() => res.write(': ping\n\n'), HEARTBEAT_MS);
    beat.unref();
    const close = () => {
      clearInterval(beat);
      set.delete(res);
      if (!set.size) this.#streams.delete(userId);
    };
    req.on('close', close);
    res.on('error', close);
    return true;
  }

  /** Sends one event to every open stream of each user. */
  send(userIds, type, data = {}) {
    const line = `event: ${type}\ndata: ${JSON.stringify(data)}\n\n`;
    for (const id of new Set(userIds)) {
      for (const res of this.#streams.get(id) ?? []) res.write(line);
    }
  }

  /** Closes every stream (used by tests and on shutdown). */
  closeAll() {
    for (const set of this.#streams.values()) for (const res of set) res.end();
    this.#streams.clear();
  }

  online(userId) {
    return this.#streams.has(userId);
  }
}
