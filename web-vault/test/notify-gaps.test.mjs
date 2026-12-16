// Web notifications vs the iPhone: per-type switches (likes and reposts off by default), message pop-ups, the
// worker path Chrome on Android needs (showNotification + notificationclick), and the Vault tab's unread count.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { TYPES, readTypes, setType, lineWanted, typeOfLine } from "../src/net/notify-prefs.js"
import { noticesFor, getVaultUnread, setVaultUnread, onVaultUnread, unreadLines, unreadFrom } from "../src/net/notify-watch.js"
import { dmNotices, readDmMark, dmOnScreen } from "../src/net/dm-notify.js"
import { showNotice, listenNoticeClicks, NOTICE_LANDING, VAULT_TOP, vaultTops } from "../src/net/notify-show.js"

const ME = "a".repeat(64), B = "b".repeat(64), C = "c".repeat(64), D = "d".repeat(64)
const memory = () => { const m = new Map(); return { getItem: k => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)) } }
const nameOf = pk => ({ [B]: "Ann", [C]: "Bob" })[pk] ?? ""

test("per-type switches start as the iPhone's: likes and reposts off, the rest on; a change is kept", () => {
  const s = memory()
  assert.deepEqual(readTypes(s), { mentions: true, replies: true, dms: true, zaps: true, follows: true, reactions: false, reposts: false })
  setType("reactions", true, s); setType("zaps", false, s)
  const t = readTypes(s)
  assert.equal(t.reactions, true); assert.equal(t.zaps, false); assert.equal(t.reposts, false)
  assert.deepEqual(TYPES.map(x => x.id), ["mentions", "replies", "dms", "zaps", "reactions", "reposts", "follows"], "the iPhone's order (AccountNotificationSection)")
  assert.deepEqual(TYPES.map(x => x.title), ["Mentions", "Replies", "Direct Messages", "Zaps", "Reactions", "Reposts", "New Followers"], "and its names")
  assert.equal(typeOfLine("quote"), "mentions"); assert.equal(typeOfLine("article"), null)
})

test("likes and reposts pop up once switched on; a switched-off kind doesn't", () => {
  const mk = (id, kind, at) => ({ id, kind, actors: [B], created_at: at, openId: "f".repeat(64), preview: "", emojis: ["🔥"], sats: 0 })
  const lines = [mk("l", "like", 30), mk("r", "repost", 20), mk("z", "zap", 10)]
  const types = { ...readTypes(memory()), reactions: true, reposts: true, zaps: false }
  const out = noticesFor(lines, { mark: 0, nameOf, now: 100, wanted: k => lineWanted(k, types) })
  assert.deepEqual(out.notices.map(n => n.title), ["Ann reacted 🔥", "Ann reposted your note"])
  assert.equal(noticesFor(lines, { mark: 0, nameOf, now: 100, wanted: k => lineWanted(k, readTypes(memory())) }).notices.length, 1, "defaults: only the zap")
})

test("messages: new ones to the user from their network pop up, not their own, Requests, or the open conversation", () => {
  const msgs = new Map([
    ["1", { id: "1", from: B, peer: B, content: "hi  there", at: 110 }],
    ["2", { id: "2", from: ME, peer: B, content: "mine", at: 120 }],
    ["3", { id: "3", from: D, peer: D, content: "stranger", at: 130 }],
    ["4", { id: "4", from: C, peer: C, content: "x".repeat(400), at: 140 }],
    ["5", { id: "5", from: B, peer: B, content: "old", at: 90 }],
  ])
  const out = dmNotices(msgs, ME, { mark: 100, hidden: new Set([D]), nameOf, now: 1000 })
  assert.deepEqual(out.notices.map(n => [n.title, n.body, n.href]), [["New message", "From Bob", undefined], ["New message", "From Ann", undefined]], "no route of its own: a click goes to the Vault list")
  for (const n of out.notices) assert.ok(!/hi|there|x{3}/.test(`${n.title} ${n.body}`), "the decrypted text never goes in a notification")
  assert.equal(out.mark, 140, "the stranger's message moved the mark too")
  assert.equal(dmNotices(msgs, ME, { mark: 100, hidden: new Set([D]), onScreen: C, nameOf }).notices.length, 1, "the open conversation doesn't pop up")
  const many = new Map(Array.from({ length: 5 }, (_, i) => [`m${i}`, { id: `m${i}`, from: i % 2 ? B : C, peer: i % 2 ? B : C, content: "x", at: 200 + i }]))
  const sum = dmNotices(many, ME, { mark: 100, nameOf, now: 1000 })
  assert.equal(sum.notices.length, 1); assert.equal(sum.notices[0].title, "5 new messages"); assert.equal(sum.notices[0].body, "From Bob and 1 more")
  const s = memory()
  assert.equal(readDmMark(ME, { storage: s, now: 77 }), 77); assert.equal(readDmMark(ME, { storage: s, now: 99 }), 77)
  assert.equal(dmOnScreen({ visibilityState: "visible" }, `#/dm/${B}`), B); assert.equal(dmOnScreen({ visibilityState: "hidden" }, `#/dm/${B}`), null)
})

function fakeWorker({ answers = true } = {}) {
  const shown = [], ls = new Set()
  const sw = {
    controller: { postMessage: m => { if (m === "nv-notify-ping" && answers) queueMicrotask(() => { for (const l of ls) l({ data: { type: "nv-notify-ready" } }) }) } },
    addEventListener: (t, f) => ls.add(f), removeEventListener: (t, f) => ls.delete(f),
    getRegistration: async () => ({ showNotification: async (title, o) => shown.push({ title, ...o }) }),
    emit: data => { for (const l of ls) l({ data }) },
  }
  return { sw, shown }
}

test("shown through the worker when it opens clicks; Chrome on Android (no page Notification) through the worker too", async () => {
  const n = { title: "Ann mentioned you", body: "hi", tag: "nv:x" }
  const { sw, shown } = fakeWorker()
  const N = function () { throw new Error("must not be used") }
  assert.equal(await showNotice(n, { sw, N }), "worker")
  assert.deepEqual(shown[0].data, { href: "#/vault/activity" }); assert.equal(shown[0].tag, "nv:x")
  const android = fakeWorker({ answers: false })
  const Throws = function () { throw new TypeError("Illegal constructor. Use ServiceWorkerRegistration.showNotification() instead.") }
  assert.equal(await showNotice(n, { sw: android.sw, N: Throws }), "worker", "an older worker still shows it")
  assert.equal(await showNotice(n, { sw: undefined, N: Throws }), "none")
})

// Every click, whatever the notice was about, lands on the Vault list at its top (Logen 01642618, as Apple and Android).
test("any click opens the Vault list and asks it for its top: from the worker and from the page", async () => {
  const { sw } = fakeWorker()
  const loc = globalThis.location, ev = globalThis.dispatchEvent
  const heard = []
  globalThis.dispatchEvent = e => heard.push(e.type)
  try {
    globalThis.location = { hash: "#/feed" }
    const stop = listenNoticeClicks(sw)
    const before = vaultTops()
    for (const href of ["#/dm/" + B, "#/thread/abc", "#/vault/likes", "https://evil.example/", undefined]) {
      globalThis.location.hash = "#/feed"
      sw.emit({ type: "nv-open", href })
      assert.equal(globalThis.location.hash, NOTICE_LANDING, String(href))
    }
    assert.equal(vaultTops(), before + 5)
    assert.deepEqual(heard, Array(5).fill(VAULT_TOP))
    stop()
    globalThis.location = { hash: "#/group/x" }
    const made = []
    const N = function (title, o) { made.push(this); this.data = o.data }
    assert.equal(await showNotice({ title: "Pi club", body: "New message", tag: "nv:group:1" }, { sw: null, N }), "page")
    assert.deepEqual(made[0].data, { href: NOTICE_LANDING })
    made[0].onclick()
    assert.equal(globalThis.location.hash, NOTICE_LANDING)
    assert.equal(heard.at(-1), VAULT_TOP)
  } finally { globalThis.location = loc; globalThis.dispatchEvent = ev }
})

test("no section, line or post routing is left in the notification code", () => {
  const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
  const show = read("src/net/notify-show.js")
  assert.doesNotMatch(show, /lineLanding|lineFocus|LINE_WAIT_MS|\?line=/)
  for (const f of ["src/net/notify-watch.js", "src/net/dm-notify.js", "src/net/group-notify.js"]) assert.doesNotMatch(read(f), /, href: /, f)
  assert.match(read("src/screens/VaultScreen.jsx"), /addEventListener\(VAULT_TOP, top\)/)
  assert.match(read("src/napplet/ReaderVaultSource.jsx"), /addEventListener\(VAULT_TOP, f\)/)
  assert.match(read("napplets/reader/index.html"), /if \(up\) \{ vtop = d\.top; out\[0\]\?\.scrollIntoView\(\{ block: "start" \}\) \}/)
})

test("sw.js: a click focuses an open app tab and tells it where to go, or opens the app there", async () => {
  const src = readFileSync(new URL("../public/sw.js", import.meta.url), "utf8")
  const handlers = {}, posted = [], opened = []
  let tabs = [{ url: "https://nostrvault.app/vault/#/feed", focus: async () => {}, postMessage: m => posted.push(m) }]
  const self = { addEventListener: (t, f) => { handlers[t] = f }, clients: { matchAll: async () => tabs, openWindow: async u => opened.push(u) }, registration: {} }
  new Function("self", "location", "caches", src)(self, new URL("https://nostrvault.app/vault/sw.js"), {})
  const click = async href => { let p; handlers.notificationclick({ notification: { data: { href }, close() {} }, waitUntil: x => { p = x } }); await p }
  await click("#/thread/abc")
  assert.deepEqual(posted, [{ type: "nv-open", href: "#/thread/abc" }])
  tabs = []
  await click("#/dm/" + B)
  assert.deepEqual(opened, ["https://nostrvault.app/vault/#/dm/" + B])
  let answer = null
  handlers.message({ data: "nv-notify-ping", source: { postMessage: m => { answer = m } } })
  assert.deepEqual(answer, { type: "nv-notify-ready" })
})

test("the Vault tab's dot follows the unread count", () => {
  let heard = 0
  const off = onVaultUnread(() => heard++)
  setVaultUnread(3); setVaultUnread(3); setVaultUnread(0)
  off()
  assert.equal(heard, 2); assert.equal(getVaultUnread(), 0)
})

test("a look at the Vault list clears the dot, follow lines included", () => {
  // A new follower's line is dated by their list, which no inbound event matches: the list's mark goes to now
  // (the iPhone's activityVisit), on the way in and on the way out.
  const screen = readFileSync(new URL("../src/screens/VaultScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /if \(mode === "activity"\) next = markSeen\(next, "activity", nowSec\(\)\)/)
  assert.match(screen, /return \(\) => \{ const s = readSeen\(me\); if \(s\) writeSeen\(me, markSeen\(s, "activity", nowSec\(\)\)\) \}/)
  const lines = [{ id: "follow-1", kind: "follow", created_at: 2_000 }, { id: "r", kind: "reply", created_at: 1_500 }]
  assert.equal(unreadLines(lines, unreadFrom(1_500, 1)).length, 1) // the old mark: newest inbound only
  assert.equal(unreadLines(lines, unreadFrom(2_100, 1)).length, 0) // marked at now
})
