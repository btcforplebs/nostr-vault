// Events this account just published (publishAction), for screens that keep their own list and want a new one in it
// at once instead of after their next read (the Music tab's "From your follows": a song you post shows straight away).
const listeners = new Set()

/** Call `cb(event)` for every event publishAction sends from now on. -> unsubscribe */
export function onPublished(cb) { listeners.add(cb); return () => listeners.delete(cb) }

/** publishAction, once a relay took it. A listener that throws never fails the publish. */
export function announcePublished(event) {
  for (const cb of listeners) try { cb(event) } catch { /* a screen's problem, not the post's */ }
}
