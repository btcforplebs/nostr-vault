// The in-memory NIP-29 relay the groups engine tests run against (moved out of groups-engine.test.mjs, unchanged but for
// taking the relay's key as `relaySk`), so the one-tap join tests can use the same one.
import { finalizeEvent, verifyEvent } from "nostr-tools/pure"

/**
 * A NIP-29 relay in memory, one state per URL. Groups: { open, closed, privateAuth, silent }. `privateAuth` groups
 * answer REQs and EVENTs with auth-required until the socket's AUTH by a member lands; `silent` never sends an OK.
 * `log` records every frame it got as [type, url, detail].
 */
export function nip29Relays({ log, down = new Set(), relaySk }) {
  const relays = new Map()
  const stateOf = url => {
    if (!relays.has(url)) relays.set(url, { events: [], members: new Map(), groups: new Map(), sockets: new Set() })
    return relays.get(url)
  }
  const sign = (url, t) => { const ev = finalizeEvent({ created_at: Math.floor(Date.now() / 1000), content: "", ...t }, relaySk); stateOf(url).events.push(ev); return ev }
  const matches = (f, ev) => (!f.kinds || f.kinds.includes(ev.kind)) && (!f.authors || f.authors.includes(ev.pubkey)) &&
    Object.entries(f).every(([k, v]) => !k.startsWith("#") || ev.tags.some(t => t[0] === k.slice(1) && v.includes(t[1]))) &&
    (f.since == null || ev.created_at >= f.since)
  class Sock {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) {
      this.url = url.replace(/\/$/, ""); this.readyState = 0; this.subs = new Map(); this.authed = ""; this.challenge = "c" + Math.random()
      log.push(["OPEN", this.url])
      setTimeout(() => {
        if (down.has(this.url)) { this.readyState = 3; this.onerror?.({}); return }
        this.readyState = 1; stateOf(this.url).sockets.add(this); this.onopen?.(); this.reply(["AUTH", this.challenge])
      })
    }
    get st() { return stateOf(this.url) }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    groupOf(id) { return this.st.groups.get(id) }
    needsAuth(id) { const g = this.groupOf(id); return g?.privateAuth && !this.authed }
    broadcast(ev) { for (const s of this.st.sockets) for (const [sid, fs] of s.subs) if (fs.some(f => matches(f, ev))) s.reply(["EVENT", sid, ev]) }
    send(raw) {
      const [type, a, ...rest] = JSON.parse(raw)
      if (type === "AUTH") {
        const ok = a.kind === 22242 && verifyEvent(a) && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
        if (ok) this.authed = a.pubkey
        log.push(["AUTH", this.url, ok])
        return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad"])
      }
      if (type === "CLOSE") { this.subs.delete(a); log.push(["CLOSE", this.url, a]); return }
      if (type === "REQ") {
        log.push(["REQ", this.url, a, rest])
        const id = rest[0]?.["#h"]?.[0] ?? rest[0]?.["#d"]?.[0]
        if (id && this.needsAuth(id)) return this.reply(["CLOSED", a, "auth-required: this group is private"])
        // relay29: a private group's content REQ is closed until AUTH, but its metadata REQ is answered without the
        // admins and members, and no CLOSED.
        const g = this.groupOf(id), readsLocked = g?.readAuth && !this.authed
        if (readsLocked && rest[0]?.["#h"]) return this.reply(["CLOSED", a, "auth-required: trying to read from a private group"])
        // relay29/khatru: the voice kind mixed with 39000-39002 in one filter is refused.
        if (rest.some(f => f.kinds?.includes(39004) && f.kinds.some(k => k >= 39000 && k <= 39002))) return this.reply(["CLOSED", a, "blocked: it's not allowed to mix metadata kinds with others"])
        this.subs.set(a, rest)
        // `limits`: each filter's `limit` newest only, as a real relay answers.
        const newest = f => new Set(this.st.events.filter(ev => matches(f, ev) && !(ev.created_at > (f.until ?? Infinity))).sort((x, y) => y.created_at - x.created_at).slice(0, f.limit))
        const some = g?.limits ? rest.map(newest) : null
        for (const ev of this.st.events) if ((some ? some.some(set => set.has(ev)) : rest.some(f => matches(f, ev))) && !(readsLocked && (ev.kind === 39001 || ev.kind === 39002))) this.reply(["EVENT", a, ev])
        return this.reply(["EOSE", a])
      }
      if (type !== "EVENT") return
      const ev = a, h = ev.tags.find(t => t[0] === "h")?.[1], g = this.groupOf(h)
      log.push(["EVENT", this.url, ev.kind, ev.id])
      if (g?.silent) return
      if (!g) return this.reply(["OK", ev.id, false, "invalid: group doesn't exist"])
      if (this.needsAuth(h)) return this.reply(["OK", ev.id, false, "auth-required: sign in first"])
      const members = this.st.members.get(h) ?? new Set()
      if (ev.kind === 9021) {
        if (members.has(ev.pubkey)) return this.reply(["OK", ev.id, false, "duplicate: already a member"])
        const code = ev.tags.find(t => t[0] === "code")?.[1]
        // `codes`: invite codes that let a join into a closed group; `queue`: a closed group takes a request for an admin.
        const coded = !!code && (g.codes ?? []).includes(code)
        if (g.closed && !coded && g.queue) { this.st.requests = [...(this.st.requests ?? []), [h, ev.pubkey]]; return this.reply(["OK", ev.id, true, ""]) }
        if (g.closed && !coded) return this.reply(["OK", ev.id, false, "restricted: this group is closed"])
        members.add(ev.pubkey); this.st.members.set(h, members)
        this.reply(["OK", ev.id, true, ""])
        const put = sign(this.url, { kind: 9000, tags: [["h", h], ["p", ev.pubkey, "member"]] })
        setTimeout(() => this.broadcast(put), 30)
        return
      }
      if (ev.kind === 9022) {
        // relay29: a leave from someone it never added is refused.
        if (g.strictLeave && !members.has(ev.pubkey)) return this.reply(["OK", ev.id, false, "unknown member"])
        members.delete(ev.pubkey); return this.reply(["OK", ev.id, true, ""])
      }
      if (ev.kind === 9 || ev.kind === 7 || ev.kind === 5) {
        if (!members.has(ev.pubkey)) return this.reply(["OK", ev.id, false, "restricted: you are not a member of this group"])
        if (this.st.events.some(e => e.id === ev.id)) return this.reply(["OK", ev.id, false, "duplicate: have it"])
        this.st.events.push(ev); this.reply(["OK", ev.id, true, ""]); this.broadcast(ev)
      }
    }
    close() { this.readyState = 3; this.st.sockets.delete(this); this.onclose?.({}) }
  }
  return {
    Sock, stateOf,
    group(url, id, opts = {}) {
      stateOf(url).groups.set(id, opts)
      sign(url, { kind: 39000, tags: [["d", id], ["name", `Group ${id}`], ...(opts.closed ? [["closed"]] : []), ...(opts.private ? [["private"]] : [])] })
      if (opts.members) {
        stateOf(url).members.set(id, new Set(opts.members))
        sign(url, { kind: 39002, tags: [["d", id], ...opts.members.map(pk => ["p", pk])] })
      }
    },
    /** Stores and broadcasts someone else's event, as a relay that keeps whatever it is given would. */
    inject(url, ev) {
      stateOf(url).events.push(ev)
      for (const s of stateOf(url).sockets) s.broadcast(ev)
    },
    /** An admin lets `pk` in: the relay adds them and writes its 9000. */
    approve(url, id, pk) {
      const st = stateOf(url), members = st.members.get(id) ?? new Set()
      members.add(pk); st.members.set(id, members)
      const put = sign(url, { kind: 9000, tags: [["h", id], ["p", pk, "member"]] })
      for (const s of st.sockets) s.broadcast(put)
    },
    kill(url) { down.add(url); for (const s of [...stateOf(url).sockets]) s.close() },
    revive(url) { down.delete(url) },
  }
}
