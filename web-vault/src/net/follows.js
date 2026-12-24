// Follow / Unfollow: a new kind 3 built on the newest one this browser can find, with the iPhone app's wipe guard
// (ContactManager.mayPublish). A kind 3 replaces the whole list, so a stale or missing base would wipe the follows:
// nothing is published unless most of the user's relays answered (never on a single answer), and never one that drops
// most of what the user had. An account that never had a list may start one once every one of its relays answered
// without one.
import { verifyEvent } from "nostr-tools/pure"
import { pool, publishRelays, PROFILE_RELAYS, uniq, socketFailure } from "./pool.js"
import { checkSigned } from "./sync.js"
import { firstTaken } from "./actions.js"
import { followError } from "./follow-failure.js"
import { refreshOwnRelays } from "./own-relay-refresh.js"
import { inTurn, timedSigner } from "./in-turn.js"

/** The one index relay that may stand in as a one-relay account's second answer (followListKnown). */
export const INDEX_RELAY = "wss://purplepag.es"

const HEX = /^[0-9a-f]{64}$/
const now = () => Math.floor(Date.now() / 1000)
/** How far ahead of this clock a kind 3 may be dated and still count. A list dated later is ignored, and a new list
 *  is never dated later than this, so one bad clock can't pin the follow list in the future for every other app. */
export const MAX_SKEW = 15 * 60
/** Why an edit can't be checked when the user's own relays aren't known: no 10002 yet, or every relay in it is one
 *  this app drops (a dead host). Both leave `listed` empty (pool.js relayLists); the message is true for both (Tron #1464). */
export const NO_OWN_RELAYS = "Your own relays aren't known: you have no relay list yet, or every relay in it is unreachable, so your newest follow list can't be checked. Nothing was changed. Fix your relays in Settings › Relays first."
/** How old this browser's own copy may be and still be built on when none of the user's relays had a list. */
export const MAX_LOCAL_AGE = 7 * 86400
const ASK_MS = 6000
/** Once most of the account's own relays sent the same newest list, how long a follow waits for the others. */
export const FOLLOW_GRACE_MS = 1000

/**
 * Whether every one of the account's own relays answered (a real EOSE) the lookup: what "you have no list" needs. With
 * no list found there is nothing to check a first list against, and the one relay that didn't answer may hold it.
 * None asked (no 10002) is never known.
 */
export const allOwnAnswered = ({ asked, answered }) => asked > 0 && answered === asked

/**
 * Whether enough relays answered to edit a list found on them: more than half of the account's own relays (`answered`
 * of `asked`), and at least two relays in all (`heard`: every relay asked that sent its EOSE, purplepag.es too;
 * defaults to `answered`). A single answer, or none, never is (Logen 2026-11-02 13:21Z): one relay may send an old copy
 * while a slower one holds a newer one another app saved (list-wipe audit 2026-11-02). The base is then the newest copy
 * among those that answered. Same rule as iOS ListMerge.ownMajority and Android ListMerge.ownMajority.
 */
export const ownMajority = ({ asked, answered, heard = answered }) => asked > 0 && answered * 2 > asked && heard >= 2

/**
 * The follow list's rule (Logen 2026-11-27, b6e725ef; iOS and Android build the same): an own write relay that never
 * connected drops out of the count (`reached`: own relays that connected, answered or slow), and the edit needs
 *  - at least 2 own relays answering (a real EOSE), always;
 *  - a list found: more than half of the reached relays answering. A slow relay that connected but sent no EOSE in
 *    time still counts against it: it may hold a newer copy;
 *  - no list found: every own relay answering, dead ones too (allOwnAnswered): a relay that didn't answer may hold
 *    the only copy, and a first list sent to it would replace that copy (Tron, PR 2611 review).
 * One exception (Logen 2026-11-27, b219c87b): an account whose 10002 lists exactly ONE own write relay may count
 * purplepag.es (INDEX_RELAY) as its second answer (`indexAnswered`: purplepag.es sent its EOSE). Only then: with 2 or
 * more own relays the indexer never counts, and no other index relay ever does.
 */
export const followListKnown = ({ asked, reached, answered, found, indexAnswered = false }) =>
  answered + (asked === 1 && indexAnswered ? 1 : 0) >= 2 &&
  (found ? answered * 2 > reached : allOwnAnswered({ asked, answered }))

/**
 * Whether a connect failure means the relay is down for this ask: only nostr-tools' own socket error or close
 * ("connection failed", "websocket closed"). A relay this app chose not to dial (cool-down, budget, socket cap, dead
 * host list, plain ws:// on https: pool.js refuse/ensureRelay), one skipped as slow, and a connect timeout may all be
 * healthy and hold the newest list, so they stay in the count as reached-but-silent (Tron, PR 2611 review). A relay
 * skipped for a cool-down that a socket failure started (`socketDown`, pool.js ensureRelay) is down too, so a second
 * follow inside the cool-down counts the same as the first (rd's dead relays, Tod 2026-11-27); a cool-down a timeout
 * started stays in the count.
 */
export const socketFailed = err => !!err?.socketDown || socketFailure(err)

/** A list edit's rule: a found copy needs ownMajority, "no list" needs allOwnAnswered. */
export const editKnown = ({ asked, answered, heard, found }) =>
  found ? ownMajority({ asked, answered, heard }) : allOwnAnswered({ asked, answered })

/** verifyEvent on a fresh copy: it trusts a "verified" flag an event object carries, and a relay or a test can set one. */
const verifiedCopy = ({ id, pubkey, created_at, kind, tags, content, sig }) => verifyEvent({ id, pubkey, created_at, kind, tags, content, sig })

/** The followed pubkeys in a kind 3, in order, once each. */
export const followsOf = ev => uniq((ev?.tags ?? []).filter(t => t[0] === "p" && HEX.test(t[1] ?? "")).map(t => t[1]))

/** The newest of these kind 3s by this author (ties: the lower id, as NIP-01 replaceable events). Lists dated
 *  MAX_SKEW or more ahead of now are skipped. */
export function newestList(lists, pubkey, at = now()) {
  let best
  for (const ev of lists) {
    if (ev?.kind !== 3 || ev.pubkey !== pubkey || ev.created_at >= at + MAX_SKEW) continue
    if (!best || ev.created_at > best.created_at || (ev.created_at === best.created_at && ev.id < best.id)) best = ev
  }
  return best
}

/**
 * One relay's answer to `filter`: { events, answered, connected }. `answered` is true only on the relay's own EOSE;
 * `connected` is false only when its socket errored or closed while connecting (socketFailed; followListKnown drops
 * those from the count). pool.querySync
 * can't be used here: it turns an unreachable relay, and a relay that times out, into the same empty answer as
 * "no list" (nostr-tools counts its EOSE timeout as an EOSE), and that is the difference the guard needs.
 */
export async function askRelay(url, filter, ms = ASK_MS) {
  let relay
  try { relay = await pool.ensureRelay(url, { connectionTimeout: ms }) } catch (err) { return { events: [], answered: false, connected: !socketFailed(err) } }
  return new Promise(resolve => {
    const events = []
    let sub = null, finished = false
    const done = answered => {
      if (finished) return
      finished = true
      clearTimeout(timer)
      try { sub?.close() } catch {}
      resolve({ events, answered, connected: true })
    }
    const timer = setTimeout(() => done(false), ms)
    try {
      // Its own timeout far past ours, so only a real EOSE calls oneose before our timer does.
      sub = relay.subscribe([filter], { eoseTimeout: ms * 10, onevent: ev => events.push(ev), oneose: () => done(true),
        onclose: () => done(false) }) // refused ("rate-limited") or gone: no answer, and none is coming
    } catch { done(false) }
  })
}

// pubkey -> the newest list a relay sent after a lookup had stopped waiting for it (findLatestList `graceMs`).
const late = new Map()
const keepLate = (pubkey, events) => {
  const ev = newestList((events ?? []).filter(e => e?.kind === 3 && e.pubkey === pubkey && verifiedCopy(e)), pubkey)
  if (ev && newestList([ev, ...(late.has(pubkey) ? [late.get(pubkey)] : [])], pubkey) === ev) late.set(pubkey, ev)
}

/**
 * The newest kind 3 of `pubkey` from the vault (Haven's outbox), the network and `known` (the list the app holds).
 * `asked`: how many of `relays` (the user's own) were asked; `answered`: how many of those sent their EOSE (purplepag.es
 * is asked too but doesn't count for either). `netFound`: a kind 3 came from one of the user's own relays (a copy from
 * purplepag.es alone may be old; it is still in `seen`, so it can be the base and counts toward the size rule).
 * Nothing found here is written to the vault: a list the guard refuses must not become the app's follows.
 * `ahead`: a list of the user's was found but dated too far ahead to count, so a list exists somewhere.
 * `heard`: how many relays asked, purplepag.es too, sent their EOSE.
 * `reached`: how many own relays connected (answered or slow); one that never connected isn't (followListKnown).
 * `indexAnswered`: purplepag.es sent its EOSE (followListKnown's one-own-relay case).
 * It waits for every relay. With `graceMs` it stops waiting that long after more than half of all the own relays, and
 * at least 2, answered with the newest list seen anywhere (Haven's and the app's copies too): one relay that never
 * answers no longer holds a follow for 6 s. Each relay not waited for counts as connected and silent, so the guard is
 * asked no less. A list one of them sends later is kept (`late`): changeFollow checks it before it publishes, and the next
 * lookup starts from it.
 * `ask` is for tests. -> { base, seen: [kind 3], asked, reached, answered, heard, indexAnswered, netFound, ahead }
 */
export async function findLatestList({ vault, pubkey, relays, known, ask = askRelay, graceMs }) {
  const filter = { kinds: [3], authors: [pubkey] }
  const own = uniq(relays)
  const asked = uniq([...own, ...PROFILE_RELAYS])
  const got = asked.map(() => null) // each relay's answer
  let held = null // Haven's lists, once read
  const [local, replies] = await new Promise(resolve => {
    let left = asked.length, grace, settled = false
    const finish = () => {
      if (settled) return
      settled = true
      clearTimeout(grace)
      resolve([held, got.map(r => r ?? { events: [], answered: false })])
    }
    // The newest list anywhere, held by more than half of all the own relays (not only of those that answered so far).
    const agreed = () => {
      const lists = got.map(r => (r?.events ?? []).filter(ev => ev?.kind === 3 && ev.pubkey === pubkey && verifiedCopy(ev)))
      const best = newestList([...held, ...(known ? [known] : []), ...lists.flat()], pubkey)
      const hold = lists.filter((l, i) => own.includes(asked[i]) && got[i]?.answered && newestList(l, pubkey)?.id === best?.id).length
      return followsOf(best).length > 0 && hold >= 2 && hold * 2 > own.length
    }
    const check = () => {
      if (settled || !held) return
      if (!left) return finish()
      if (graceMs === undefined) return
      if (!agreed()) { clearTimeout(grace); grace = undefined } else grace ??= setTimeout(finish, graceMs)
    }
    vault.outbox.query(filter).catch(() => []).then(evs => { held = [...evs, ...(late.has(pubkey) ? [late.get(pubkey)] : [])]; check() })
    asked.forEach((url, i) => Promise.resolve().then(() => ask(url, filter)).catch(() => ({ events: [], answered: false })).then(r => {
      if (settled) return keepLate(pubkey, r?.events)
      got[i] = r
      left--
      check()
    }))
  })
  const net = replies.flatMap(r => r.events).filter(ev => ev?.kind === 3 && ev.pubkey === pubkey && verifiedCopy(ev))
  const answered = replies.filter((r, i) => r.answered && own.includes(asked[i])).length
  const heard = replies.filter(r => r.answered).length
  const indexAnswered = replies.some((r, i) => asked[i] === INDEX_RELAY && !own.includes(INDEX_RELAY) && r.answered)
  // A reply that doesn't say (a test's ask) counts as connected: never dropping a relay is the old, stricter count.
  const reached = replies.filter((r, i) => own.includes(asked[i]) && (r.answered || r.connected !== false)).length
  const at = now()
  const mine = [...local, ...net, ...(known ? [known] : [])].filter(ev => ev?.kind === 3 && ev.pubkey === pubkey)
  const seen = mine.filter(ev => ev.created_at < at + MAX_SKEW)
  const netFound = replies.some((r, i) => own.includes(asked[i]) &&
    r.events.some(ev => ev?.kind === 3 && ev.pubkey === pubkey && verifiedCopy(ev) && ev.created_at < at + MAX_SKEW))
  return { base: newestList(seen, pubkey, at), seen, asked: own.length, reached, answered, heard, indexAnswered, netFound, ahead: mine.length > seen.length }
}

/** The tags of `base` with `target` followed or not. Every other tag, and the content, are kept as they were. */
export function editedTags(base, target, follow) {
  const tags = (base?.tags ?? []).filter(t => !(t[0] === "p" && t[1] === target))
  if (follow) tags.push(["p", target])
  return tags
}

/**
 * Why this list may not be published, or "" if it may. The rules, in order:
 *  - followListKnown: own relays that never connected drop out; at least 2 own relays must have answered, and more
 *    than half of the reached ones for a found list, and the base is the newest copy among them. A copy one relay sent
 *    alone isn't enough: a slower one may hold a newer list another app saved (list-wipe audit, Logen 2026-11-02).
 *  - no base list found: every own relay must have answered, dead ones too (followListKnown), then a first list of
 *    one follow, as iOS (loadConfirmsList with foundList false). Refused for an unfollow, when the app shows follows,
 *    and when a list was found dated ahead (`ahead`): those mean a list exists somewhere;
 *  - nothing that would be empty, unless it is a single unfollow of the last follow (1 -> 0, as iOS);
 *  - the base itself must not be a shrunken copy: if the most follows any list we saw had (or the app shows) is over
 *    10, the result must keep at least half of it (iOS shouldBlockPublish). This catches a relay that returns an old
 *    or truncated list newer-dated than the real one.
 *  - no list came from the user's relays and the base (then this browser's copy) is over MAX_LOCAL_AGE old: refuse.
 *    The size rule can't catch that case (the base and the app's count are the same copy), and an old copy would drop
 *    every follow since and bring back anyone unfollowed on another client.
 */
export const wipeGuard = o => guardRefusal(o)?.text ?? ""

/** wipeGuard's refusal with its kind: -> { code, text } (codes as follow-failure.js), or null when the edit may go out. */
export function guardRefusal({ base, tags, target, follow, seen = [], appCount = 0, asked = 0, reached = asked, answered = 0, indexAnswered = false, netFound = false, ahead = false, at = now() }) {
  const no = (code, text) => ({ code, text })
  if (!asked) return no("noOwnRelays", NO_OWN_RELAYS)
  if (!followListKnown({ asked, reached, answered, found: !!base, indexAnswered })) {
    // One relay listed and neither it nor purplepag.es answered: adding a relay is the fix (Tao, Android #2612).
    // When one of the two answered, the 0/1-answered reasons below say "try again".
    if (asked === 1 && !answered && !indexAnswered) return no("oneRelay", "Your relay list has only one relay, and your newest follow list needs two of your relays to answer before it can be checked. Nothing was changed. Add a relay in Settings › Relays, then try again.")
    if (!answered) return no("noAnswer", "None of your relays answered, so your newest follow list isn't known and nothing was changed. Try again when they're reachable.")
    if (answered < 2) return no("oneAnswer", "Only one relay answered, so your newest follow list isn't known (another may hold a newer copy) and nothing was changed. Try again shortly.")
    if (base) return no("relays", `Only ${answered} of your ${reached} relays answered, so your newest follow list isn't known (one that didn't may hold a newer copy) and nothing was changed. Try again when more of them are reachable.`)
    return no("relays", `${answered} of your ${asked} relays answered and none had a follow list. Your first one needs every relay to answer, so nothing was changed. Try again shortly.`)
  }
  if (!base && (!follow || appCount > 0 || ahead))
    return no("notFound", "Your follow list wasn't found on your relays, so nothing was changed. Try again when they answer.")
  if (base && !netFound && base.created_at < at - MAX_LOCAL_AGE) {
    const day = new Date(base.created_at * 1000).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" })
    return no("staleLocal", `Your relays no longer have your follow list and this browser's copy is from ${day}, so nothing was changed. Open the app on your phone, or try again when your relays are reachable.`)
  }
  const before = followsOf(base), after = new Set(followsOf({ tags }))
  const single = !follow && before.includes(target) && after.size === before.length - 1
  if (!after.size && !single) return no("empty", "This would publish an empty follow list, so it wasn't published.")
  const most = Math.max(appCount, ...seen.map(ev => followsOf(ev).length))
  if (most > 10 && after.size < most / 2)
    return no("shrink", `Your newest follow list has ${before.length} follows but you had ${most}. Publishing it would drop most of them, so nothing was changed.`)
  return null
}

/**
 * Follow or unfollow `target`: find the newest list, edit it, guard it, sign it, send it to the write relays, then
 * store it in Haven's outbox. Throws (and publishes nothing) when the guard refuses. `ownRelays`: the relays the
 * user's 10002 names (account.relays.listed), the only ones that decide whether the list is known, never the defaults
 * that `readRelays`/`writeRelays` fall back to. None known here and the 10002 is looked up first (`refreshRelays`,
 * own-relay-refresh.js); the follow is refused only when that finds no list, or its relays don't answer.
 * One change at a time (in-turn.js): a second follow waits for the first, so it is built on the list with it in.
 * -> { event, follows, taken: the first network relay's URL, settled: Promise<[{url, ok, message, local}]> }
 */
export const setFollow = change => inTurn(`3:${change.pubkey}`, () => changeFollow({ ...change, signer: timedSigner(change.signer) }))
  .catch(e => { throw e?.cancelled ? followError("cancelled", change) : e }) // Cancel while it waited its turn

async function changeFollow({ vault, signer, pubkey, target, follow, readRelays, writeRelays, ownRelays = [], known, appCount = 0, ask, publish = (urls, ev) => pool.publish(urls, ev), refreshRelays = refreshOwnRelays, graceMs = FOLLOW_GRACE_MS }) {
  if (!HEX.test(target ?? "")) throw new Error("That isn't a profile that can be followed.")
  if (target === pubkey) throw new Error("You can't follow or unfollow yourself.")
  // No own write relays known on this page: look the relay list up (and save it) before deciding anything. Only a list
  // confirmed missing says "no relay list"; relays that never answered say so (own-relay-refresh.js, iOS #3451).
  if (!ownRelays?.length) {
    const got = await refreshRelays({ vault, pubkey, relays: writeRelays ?? [], ask: ask ?? askRelay })
    if (got.outcome === "none") throw followError("noRelayList", { follow })
    if (got.outcome !== "found") throw followError("relayListUnknown", { follow })
    ownRelays = got.relays.listed
    writeRelays = got.relays.write
  }
  const { base, seen, asked, reached, answered, indexAnswered, netFound, ahead } = await findLatestList({ vault, pubkey, relays: ownRelays, known, ask, graceMs })
  const tags = editedTags(base, target, follow)
  const refused = guardRefusal({ base, tags, target, follow, seen, appCount, asked, reached, answered, indexAnswered, netFound, ahead })
  // The tap's banner gives the reason in the apps' wording (follow-failure.js); exits with no shared text keep the
  // guard's own sentence.
  if (refused) throw followError(refused.code, { follow, answered, asked, detail: refused.text })
  // Newer than the base, so no relay keeps the old list over this one on a same-second tie. findLatestList only
  // picks a base dated before now + MAX_SKEW, so this is never later than that.
  const template = { kind: 3, created_at: Math.max(now(), (base?.created_at ?? 0) + 1), tags, content: base?.content ?? "" }
  // A relay the lookup stopped waiting for sent a newer list while the signer was asked: this one is out of date, so it
  // goes nowhere. The next try is built on that newer list.
  const send = (urls, ev) => {
    if (late.has(pubkey) && newestList([base, late.get(pubkey)].filter(Boolean), pubkey) !== base) throw new Error("A newer follow list just came in from one of your relays. Nothing changed. Try again.")
    return publish(urls, ev)
  }
  const { event, taken, settled } = await publishFollowList({ vault, signer, pubkey, template, writeRelays, publish: send }).catch(e => {
    throw followError(e?.code ?? "other", { follow, detail: e?.code === "vault" ? e.reason : String(e?.message ?? e) })
  })
  // Following Backup keeps the old list and the new one (loaded late: that module imports this one).
  import("./follow-backup.js").then(b => b.keepFollowChange(pubkey, base, event)).catch(() => {})
  return { event, follows: followsOf(event), taken, settled }
}

/**
 * Sign `template` (a kind 3), send it to the write relays, then store it in Haven's outbox. Throws when it can't be
 * signed, no network relay took it, or Haven refused it. -> { event, taken: the first network relay's URL, settled }
 */
export async function publishFollowList({ vault, signer, pubkey, template, writeRelays, publish = (urls, ev) => pool.publish(urls, ev) }) {
  const tagged = (e, code) => Object.assign(e instanceof Error ? e : new Error(String(e)), { code })
  let signed
  try { signed = await signer.signEvent(template) } catch (e) { throw tagged(e, e?.cancelled ? "cancelled" : "signer") }
  if (!signed) throw tagged(new Error("Your signer didn't sign it."), "signer")
  let event
  try { event = checkSigned(signed, template, pubkey) } catch (e) { throw tagged(e, signed.pubkey !== pubkey ? "signerKey" : "signerChanged") }
  // Network first: the vault keeps it (and the app shows it) only once a relay took it, so a follow that went
  // nowhere is never shown as done (iOS rolls those back).
  const { network, local: own } = publishRelays(writeRelays)
  const urls = [...network, ...own]
  // Done once one network relay took it, not at the slowest relay's answer (one that never answers held Follow for
  // 5 s); the other sends carry on in the background, and `settled` says how each went.
  const sends = publish(urls, event)
  const settled = Promise.allSettled(sends).then(results => results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled", message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason), local: i >= network.length })))
  const first = await firstTaken(sends.slice(0, network.length))
  if (first < 0) throw tagged(new Error(`No relay took it (0 of ${network.length}), so nothing changed. Try again.`), "refused")
  const stored = await vault.outbox.event(event)
  if (!stored.ok && !/^duplicate:/.test(stored.message)) throw Object.assign(tagged(new Error(`Sent, but your vault refused the follow list: ${stored.message}`), "vault"), { reason: stored.message })
  return { event, taken: urls[first], settled }
}

/** The badge next to someone's name: "mutual", "following", "follows-you" or "". */
export function relation(iFollow, theyFollowMe) {
  return iFollow && theyFollowMe ? "mutual" : iFollow ? "following" : theyFollowMe ? "follows-you" : ""
}
