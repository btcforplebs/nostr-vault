// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md, Logen go 2026-12-11): the words,
// and the pure parts of the page. Three lists answer three questions: where your posts go (10002 write), where you read
// (10002 read) and where your messages arrive (10050). One draft holds all three until Save; the health line is read
// from the lists as last published and the relays' live status, never fetched. Twin of iPhone/Mac and Android (next).
import { RECOMMENDED_RELAYS } from "../../net/pool.js"
import { sameRelay } from "../../net/list-edit.js"

/** The plan's words (§1.1, §3, §4), the same on every platform. */
export const RELAYS_WORDS = {
  intro: "Relays are servers that carry your posts and messages. You can use any you like; Nostr Vault starts you with good ones.",
  posts: { title: "Where your posts go", nostr: "Outbox", footer: "People who follow you read your posts here." },
  read: { title: "Where you read", nostr: "Inbox", footer: "Replies and mentions reach you here. Posts from people you follow come from their own relays." },
  messages: { title: "Where your messages arrive", nostr: "DM inbox", footer: "Private messages to you are sent here. Two is safer than one." },
  missingPosts: "Missing posts from someone?",
  feedLink: "Feed settings can also look on public relays.",
  add: "Add a relay",
  addButton: "Add",
  addFooter: "It goes in this list. Save publishes it so other apps see it too.",
  none: "None yet.",
  remove: "Remove",
  undo: "Undo",
  vault: "Your Vault",
  vaultHere: "In this browser",
  vaultRunning: "Running",
  vaultFooter: "Keeps a copy of everything you post and receive. Only you can reach it, so it isn't in the lists above.",
  recommended: "Recommended",
  recommendedFooter: "Picked for you: open to everyone, fast from here, or where people you follow post.",
  starterSub: "Works for posts, reading and messages",
  followsSub: n => `${n} ${n === 1 ? "person" : "people"} you follow post here`,
  fastSub: ms => `Fast from here · ${ms} ms`,
  advanced: "Advanced",
  advancedSub: "Relays used only on this device, blocked relays, starting over",
  save: n => `Save (${n} ${n === 1 ? "change" : "changes"})`,
  saving: "Publishing…",
  discard: "Discard changes",
  publishTitle: "Publish your relays?",
  publishBody: "Other Nostr apps will use these lists too. Nothing else changes.",
  // No relay list anywhere (Logen 2026-12-16): the relays never said "none" in time, so Save asks once, then publishes.
  noListTitle: "No relay list found anywhere. Publish this one?",
  noListBody: "None of your relays or the list indexers sent a relay list for your account. Publishing makes this your relay list, and other Nostr apps will use it.",
  // The DM inbox, the same (Logen 2026-12-16, 98fe1822).
  noInboxTitle: "No DM inbox list found anywhere. Publish this one?",
  noInboxBody: "None of your relays or the list indexers sent a DM inbox list for your account. Publishing makes these the relays where your messages arrive.",
  publish: "Publish",
  keepEditing: "Keep editing",
  // Each list's Save reported on its own, so one that went out is never called unchanged (Tron #3508 1).
  published: (list, line) => `${list}: ${line}`,
  notSaved: (list, why) => `${list} not saved: ${why}`,
  relayList: "Relay list",
  dmInbox: "DM inbox",
  reload: "Reload to use the new lists here.",
}

/** A draft moved onto a newer copy of the list it was made from: what was changed on screen (against `was`, what the
 *  draft started from) stays changed, everything else is the newer copy's. Works for rows and for plain addresses. */
export function rebased(draft, was, now) {
  const urlOf = x => x?.url ?? x, find = (list, x) => list.find(y => sameRelay(urlOf(y), urlOf(x)))
  const same = (a, b) => a === b || (!!a && !!b && !!a.read === !!b.read && !!a.write === !!b.write)
  const edited = draft.filter(x => !same(x, find(was, x)))
  const dropped = was.filter(x => !find(draft, x))
  const kept = now.filter(x => !find(dropped, x)).map(x => find(edited, x) ?? x)
  return [...kept, ...edited.filter(x => !find(now, x))]
}

/** The health line (§3): `tone` is the dot, `fix` what its button adds to. */
export const HEALTH_WORDS = {
  fine: "Everything's working",
  checking: "Checking your relays…",
  offline: "You're offline. Your posts wait in your Vault and go out when you're back.",
  noPosts: "Your posts aren't going anywhere. Add a relay so people can read you.",
  noInbox: "Nobody can send you private messages yet.",
  noneAnswering: "None of your relays are answering. Your posts and messages can't get through.",
  unchecked: "Your relays couldn't be checked just now, so this may not be your newest list. Check again before you change it.",
  fix: "Add recommended relays",
  checkAgain: "Check again",
  confirmTitle: hosts => `Add ${listWords(hosts)}?`,
  confirmBody: what => `They'll carry your ${what}. You can change this any time.`,
  confirmAlso: n => `Your other ${n} ${n === 1 ? "change is" : "changes are"} published too.`,
  confirm: "Add and publish",
  cancel: "Cancel",
}

/** Advanced (§4). The web keeps no device-only list and the browser checks certificates itself, so it has two of the
 *  four sections the apps have plus a read-only look-up list. */
export const ADVANCED_WORDS = {
  title: "Advanced",
  device: "Used only on this device",
  deviceFooter: "Nostr Vault uses these to look people up and fill gaps. They're never published.",
  lookups: "Look-ups",
  blocked: "Blocked relays",
  blockedFooter: "Nostr Vault never connects to these, even when someone you follow uses them. Other Nostr apps see this list too.",
  blockedEmpty: "No blocked relays.",
  unblock: "Unblock",
  startOver: "Start over with recommended relays",
  startOverConfirm: "Replace all three lists with the recommended relays? Relays you added are turned off. Saving removes them from your list.",
  startOverButton: "Start over",
}

export const host = url => String(url).replace(/^wss:\/\//, "")
const listWords = items => items.length < 2 ? items.join("") : `${items.slice(0, -1).join(", ")} and ${items.at(-1)}`

/** Which 10002 job each list is. */
export const JOB = { posts: "write", read: "read" }

/**
 * One list's rows for its section: the draft's relays doing that job, then any the saved list had that the draft
 * dropped (`removed`, drawn struck through with Undo until Save). `rows`/`saved`: 10002 rows; for messages pass the
 * 10050 urls as `{ url }` rows and `job` null.
 */
export function sectionRows(rows, saved, job) {
  const has = r => (job ? !!r[job] : true)
  const on = rows.filter(has).map(r => ({ url: r.url, removed: false }))
  const gone = saved.filter(has).filter(s => !on.some(r => sameRelay(r.url, s.url))).map(s => ({ url: s.url, removed: true }))
  return [...on, ...gone]
}

/** A 10002 job switched for one relay. Unlike list-edit.js setJob, the last job may go: the row stays in the draft with
 *  neither, and Save leaves it out (relayTags). A relay not in the draft is added with just that job. */
export function setRowJob(rows, url, job, on) {
  if (!rows.some(r => sameRelay(r.url, url))) return on ? [...rows, { url, read: job === "read", write: job === "write" }] : rows
  return rows.map(r => (sameRelay(r.url, url) ? { ...r, [job]: on } : r))
}

/** A message relay switched on or off. */
export const setMessage = (urls, url, on) =>
  on ? (urls.some(u => sameRelay(u, url)) ? urls : [...urls, url]) : urls.filter(u => !sameRelay(u, url))

/** How many relays the Save bar counts as changed: one per relay whose jobs moved in 10002, one per relay added to or
 *  taken from 10050. */
export function changeCount(rows, saved, urls, savedUrls) {
  const jobs = list => r => { const x = list.find(s => sameRelay(s.url, r.url)); return `${!!x?.read}${!!x?.write}` }
  const all = [...rows, ...saved.filter(s => !rows.some(r => sameRelay(r.url, s.url)))]
  const relays = all.filter(r => jobs(rows)(r) !== jobs(saved)(r)).length
  const inbox = urls.filter(u => !savedUrls.some(s => sameRelay(s, u))).length + savedUrls.filter(s => !urls.some(u => sameRelay(u, s))).length
  return relays + inbox
}

/** The health fix (§3, Logen Q1: publishes after one confirm): the recommended relays missing from the lists `fix`
 *  names, added, never replacing anything. -> { rows, urls, added: [url] } */
export function addRecommended(rows, urls, fix) {
  const toPosts = fix === "posts" || fix === "all", toRead = fix === "all", toMessages = fix === "messages" || fix === "all"
  const added = new Set()
  for (const u of RECOMMENDED_RELAYS) {
    const r = rows.find(x => sameRelay(x.url, u))
    if (toPosts && !r?.write) { rows = setRowJob(rows, r?.url ?? u, "write", true); added.add(u) }
    const r2 = rows.find(x => sameRelay(x.url, u))
    if (toRead && !r2?.read) { rows = setRowJob(rows, r2?.url ?? u, "read", true); added.add(u) }
    if (toMessages && !urls.some(x => sameRelay(x, u))) { urls = [...urls, u]; added.add(u) }
  }
  return { rows, urls, added: [...added] }
}

/** What the fix carries, for its confirm ("They'll carry your …"). */
/** Why the fix can't publish what it would make: the same rules as the Save bar (Tron #3508 3). */
export function fixProblem(next, { relayProblem, needsOne }) {
  return relayProblem(next.rows) || (!next.urls.length ? needsOne : "")
}

export const fixCarries = fix => ({ posts: "posts", messages: "messages", all: "posts and messages" })[fix] ?? "posts"

/** Start over (Advanced): every recommended relay on in all three lists, first; every other relay kept but turned off,
 *  so a switch brings it back before Save. */
export function startOver(rows) {
  const rec = RECOMMENDED_RELAYS.map(url => ({ url: rows.find(r => sameRelay(r.url, url))?.url ?? url, read: true, write: true }))
  return { rows: [...rec, ...rows.filter(r => !RECOMMENDED_RELAYS.some(u => sameRelay(u, r.url))).map(r => ({ ...r, read: false, write: false }))], urls: [...RECOMMENDED_RELAYS] }
}

/**
 * The health line (§3): worst first, from the lists as last published (`saved` 10002 rows, `savedUrls` 10050 or null
 * while it loads) and each listed relay's row status (net/relay-row-status.js rowStatus). `loading`: the 10002 isn't
 * known yet. `unchecked`: a list came back unchecked (relays silent): an empty one then proves nothing, so the line asks
 * to check again rather than calling the account broken (Tron #3508 2).
 * -> { id, tone: "ok" | "probing" | "down", text, fix?: "posts" | "messages" | "all", check?: true }
 */
export function relaysHealth({ online = true, loading = false, unchecked = false, saved = [], savedUrls = null, statuses = [] }) {
  const say = (id, tone, extra) => ({ id, tone, text: HEALTH_WORDS[id], ...extra })
  if (!online) return say("offline", "probing")
  if (loading) return say("checking", "probing")
  if (unchecked) return say("unchecked", "slow", { check: true })
  if (!saved.some(r => r.write)) return say("noPosts", "down", { fix: "posts" })
  if (savedUrls && !savedUrls.length) return say("noInbox", "down", { fix: "messages" })
  const counted = statuses.filter(s => s.tone !== "off" && s.tone !== "skipped")
  if (counted.some(s => s.online === null)) return say("checking", "probing")
  if (counted.length && counted.every(s => s.online === false)) return say("noneAnswering", "down", { fix: "all", check: true })
  return say("fine", "ok")
}

/** A list read that found no copy anywhere though a relay answered (list-edit.js latestList `noneFound`): Save may
 *  publish a first one after one confirm (Logen 2026-12-16). */
export const firstListOf = l => !!l && !l.pending && !l.checked && !!l.noneFound && !l.event
