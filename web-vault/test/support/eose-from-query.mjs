// The Following sync asks each relay through net/relay-ask.js, which reads pool.subscribeEose (to tell an EOSE from a
// relay that closed the REQ or timed out). Tests that fake relays by replacing pool.querySync get the same answers
// through subscribeEose with this: whatever their querySync returns comes back as the events and a real EOSE, and a
// querySync that throws comes back as a relay that closed the REQ.
// When querySync isn't faked (a test's mock was restored), the pool's own subscribeEose answers: the real querySync
// calls subscribeEose, so delegating to it then would loop for ever.
export function eoseFromQuerySync(pool) {
  const realQuery = pool.querySync, realEose = pool.subscribeEose
  pool.subscribeEose = (urls, filter, params) => {
    if (pool.querySync === realQuery) return realEose.call(pool, urls, filter, params)
    let closed = false
    Promise.resolve().then(() => pool.querySync(urls, filter, params)).then(
      evs => { if (closed) return; for (const ev of evs ?? []) params.onevent?.(ev); params.onclose?.(urls.map(url => ({ url, reason: "closed automatically on eose" }))) },
      err => { if (!closed) params.onclose?.(urls.map(url => ({ url, reason: String(err?.message ?? err) }))) })
    return { close() { closed = true } }
  }
}
