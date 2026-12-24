// The box's own trust ranking, brought to this page by itself: Hops 3 to 5 on the globe and Follow Distance past 2,
// with no file to save and add. The box works it out (haven-go trust_rank_job.go) and hands it over at
// GET /api/box/trust-rank (haven-go/internal/box/routes_trust_rank.go), to its first account only. It goes where an
// added file goes (net/rank-copy-store.js), so every screen reads it as before, and whatever was there stays when the
// box has nothing newer. The checks against your follows that a picked file gets (net/rank-copy-import.js) aren't made:
// they are there because a file doesn't say who made it, and this comes from the box that serves this page.
//
// Each ask is one signature, so it isn't asked while the kept ranking is from today, and only once the box has said
// this is its first account. It waits until the page is up and idle, so the feed comes first.
import { boxApi } from "./api.js"
import { MAX_AHEAD_S } from "../net/rank-copy-import.js"
import { keepRankCopy, storedRankCopy } from "../net/rank-copy-store.js"

/** The box ranks again once a day (trustRankRefresh): a ranking younger than this isn't asked about. */
export const FRESH_S = 20 * 3600
const FIRST_MS = 4_000            // after the page starts
const AGAIN_MS = 60 * 60 * 1000   // while the page stays open
const LOOK_S = 60                 // the sheet opened: asked again unless just asked

const idle = () => new Promise(r => (globalThis.requestIdleCallback ? requestIdleCallback(() => r(), { timeout: 3000 }) : setTimeout(r, 0)))

/**
 * The page's ranking from the box. `state`: undefined (not asked yet) | "ready" | "same" (nothing newer) | "none"
 * (`why`: "working", "off" or "") | "damaged" | "tooBig" | "future" | "notFirst" | "failed" (`error`). `builtAt`: the
 * box's ranking's, unix seconds. `asking`: a call is on its way.
 * `api`: { trustRank(since) }; `account`: the page's boxAccountCheck (box-vault.js).
 */
export function boxRankCheck({ api, account, pubkey, now = () => Math.floor(Date.now() / 1000) }) {
  const subs = new Set()
  let s = { state: undefined, why: "", builtAt: 0, error: "", asking: false }
  let askedAt = 0, running = null, stopped = false
  const set = patch => { s = { ...s, ...patch }; for (const f of [...subs]) f(s) }

  // The page asks who this account is once when it starts (state undefined until then): wait for that answer, as a
  // second ask in the same second is the same signature, which the box refuses as used.
  const known = () => new Promise(r => { const off = account.subscribe(() => { off(); r() }) })
  const ask = async () => {
    if (account.state === undefined) await known()
    else if (account.state === null) await account.check()
    if (account.state == null) return { state: "failed", error: account.error ?? "it didn't answer." }
    if (account.state !== "first") return { state: "notFirst" }
    const kept = await storedRankCopy(pubkey)
    const got = await api.trustRank(kept?.builtAt ?? 0)
    if (got.state !== "ready") return { state: got.state ?? "failed", why: got.why ?? "", builtAt: got.builtAt ?? 0 }
    if (got.ranking?.builtAt > now() + MAX_AHEAD_S) return { state: "future" }
    await idle()
    if (stopped) return {}
    // Read with every check a file's rows get: this account, this version, each row (trust-rank-copy.js parse).
    const { shown } = await keepRankCopy(pubkey, got.ranking)
    return shown ? { state: "ready", builtAt: got.ranking.builtAt } : { state: "damaged" }
  }
  /** Asks the box now. One ask at a time. */
  const check = () => running ??= (async () => {
    set({ asking: true })
    const got = await ask().catch(e => ({ state: "failed", error: String(e?.message ?? e) }))
    askedAt = now(); running = null
    if (!stopped) set({ why: "", error: "", ...got, asking: false })
  })()
  return {
    // An added account is told so without an ask.
    get now() { return s.state === undefined && account.state && account.state !== "first" ? { ...s, state: "notFirst" } : s },
    subscribe(f) { subs.add(f); return () => subs.delete(f) },
    check,
    /** Asks unless the ranking here is from today, or the box isn't known to be this account's. */
    async checkIfOld() {
      if (account.state !== "first") return
      const kept = await storedRankCopy(pubkey)
      if (!stopped && !(kept && now() - kept.builtAt < FRESH_S)) await check()
    },
    /** The sheet opened: what it says about a missing ranking should be from now. */
    look() { if (now() - askedAt >= LOOK_S) return check() },
    stop() { stopped = true; subs.clear() },
  }
}

let current = null
/** The page's boxRankCheck, or null off a box. */
export const boxRank = () => current

/** Starts it for the signed-in account. -> stop() */
export function startBoxRank({ signer, account, pubkey, api = boxApi({ signer }), firstMs = FIRST_MS, againMs = AGAIN_MS }) {
  const rank = current = boxRankCheck({ api, account, pubkey })
  // Never for a page nobody is looking at: it asks when it is next in front.
  const go = () => { idle().then(() => rank.checkIfOld()).catch(() => {}) }
  let late = false
  const seen = () => { if (late && !document.hidden) { late = false; go() } }
  const due = () => { if (globalThis.document?.hidden) late = true; else go() }
  globalThis.document?.addEventListener?.("visibilitychange", seen)
  let first = null, again = null
  const begin = () => { if (!first && account.state === "first") { first = setTimeout(due, firstMs); again = setInterval(due, againMs) } }
  const off = account.subscribe(begin)
  begin()
  return () => { off(); globalThis.document?.removeEventListener?.("visibilitychange", seen); clearTimeout(first); clearInterval(again); rank.stop(); if (current === rank) current = null }
}

/** What the sheet says when the box's ranking isn't in use, or null. `had`: a ranking is here all the same. */
export function boxRankSays({ state, why, error }, had) {
  const line = {
    none: why === "working" ? "Your box is still working out your ranking. The first time can take hours. It shows up here by itself."
      : why === "off" ? "Trust ranking is turned off on this box."
      : "Your box hasn't worked out your ranking yet. It shows up here by itself once it has.",
    damaged: "The ranking on your box is damaged, so it wasn't used. The box makes a new one about once a day.",
    tooBig: "The ranking on your box is too big for this page.",
    future: "The ranking on your box is dated in the future. Check the date and time on the box and on this device.",
    notFirst: "Your box gives its ranking only to the account it was set up for.",
    failed: `Couldn't get the ranking from your box: ${error}`,
  }[state]
  return line ? (had ? `${line} The ranking you had is still here.` : line) : null
}

/** Whether the ranking here is the box's, which a Remove would only bring back. `copy`: rankCopyFor's. */
export const isBoxRank = ({ state, builtAt }, copy) => !!copy && (state === undefined || state === "ready" || state === "same" && copy.builtAt <= builtAt)
