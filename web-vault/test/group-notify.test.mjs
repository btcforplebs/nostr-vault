// Group chats light the Messages dot and raise notifications as DMs do (Tal's check, 12-06): net/group-notify.js picks
// the notices, titled with the group's name (never "DM"), each opening its group; components/useUnreadTotal.js adds
// groups with something unread to the Messages count.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { groupNotices, groupOnScreen, readGroupMark, groupSenders } = await import("../src/net/group-notify.js")
const { accountGroupUnread } = await import("../src/components/useUnreadTotal.js")
const { unreadGroups, markGroupSeen } = await import("../src/net/group-seen.js")
const { groupKey } = await import("../src/net/group-ref.js")

const me = "a".repeat(64), alice = "b".repeat(64), bob = "c".repeat(64)
const storage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v), removeItem: k => m.delete(k) } }
const pi = { relay: "wss://g.example", id: "pi" }, quiet = { relay: "wss://g.example", id: "quiet" }
const msg = (id, from, at, text = "hi") => ({ id, from, at, text, mine: from === me })
const state = (byGroup, who = me) => ({
  me: who,
  entries: [{ ref: pi, name: "pi" }, { ref: quiet, name: "quiet" }],
  groups: new Map([[groupKey(pi), { loaded: true, info: { name: "Pi club" }, messages: byGroup.pi ?? [] }], [groupKey(quiet), { loaded: true, info: null, messages: byGroup.quiet ?? [] }]]),
})
const nameOf = pk => (pk === alice ? "Alice" : "")

test("a new group message raises a notice titled with the group's name that opens that group", () => {
  const g = state({ pi: [msg("1", alice, 90), msg("2", alice, 120)] })
  const out = groupNotices(g, me, { mark: 100, nameOf, now: 200 })
  assert.equal(out.notices.length, 1)
  assert.deepEqual(out.notices[0], { title: "Pi club", body: "New message from Alice", tag: "nv:group:2", href: `#/group/${encodeURIComponent(groupKey(pi))}` })
  assert.equal(out.mark, 120)
  assert.ok(out.notices.every(n => !/\bDM\b/.test(n.title + n.body)))
})

test("with Show message text on, the body is who wrote and what; a group with no 39000 name uses the list's", () => {
  const g = state({ quiet: [msg("3", alice, 150, "lunch at noon?")] })
  const [n] = groupNotices(g, me, { mark: 100, nameOf, now: 200, showText: true }).notices
  assert.equal(n.title, "quiet")
  assert.equal(n.body, "Alice: lunch at noon?")
})

test("never my own message, a blocked sender, the group on screen, or one already seen there", () => {
  const g = state({ pi: [msg("1", me, 150), msg("2", bob, 151)], quiet: [msg("3", alice, 152)] })
  assert.equal(groupNotices(g, me, { mark: 100, blocked: new Set([bob]), onScreen: groupKey(quiet), now: 200 }).notices.length, 0)
  assert.equal(groupNotices(g, me, { mark: 100, blocked: new Set([bob]), seen: { [groupKey(quiet)]: 152 }, now: 200 }).notices.length, 0)
  const out = groupNotices(g, me, { mark: 100, blocked: new Set([bob]), now: 200 })
  assert.deepEqual(out.notices.map(n => n.tag), ["nv:group:3"])
  assert.equal(out.mark, 152) // every message moves the mark, shown or not
})

test("groups loaded for another account raise nothing; more than three at once is one summary", () => {
  assert.equal(groupNotices(state({ pi: [msg("1", alice, 150)] }, bob), me, { mark: 100, now: 200 }).notices.length, 0)
  const g = state({ pi: [msg("1", alice, 150), msg("2", alice, 151), msg("3", bob, 152)], quiet: [msg("4", alice, 153)] })
  const out = groupNotices(g, me, { mark: 100, nameOf, now: 200 })
  assert.equal(out.notices.length, 1)
  assert.equal(out.notices[0].title, "4 new messages in your groups")
  assert.equal(out.notices[0].body, "In quiet and 1 more")
  assert.equal(out.notices[0].href, "#/messages")
  const one = groupNotices(state({ pi: [msg("1", alice, 150), msg("2", alice, 151), msg("3", alice, 152), msg("4", alice, 153)] }), me, { mark: 100, nameOf, now: 200 })
  assert.equal(one.notices[0].title, "4 new messages in Pi club")
  assert.equal(one.notices[0].href, `#/group/${encodeURIComponent(groupKey(pi))}`)
})

test("a future-dated message can't hold the mark ahead of now; the first mark is now", () => {
  assert.equal(groupNotices(state({ pi: [msg("1", alice, 999)] }), me, { mark: 100, now: 200 }).mark, 200)
  const s = storage()
  assert.equal(readGroupMark(me, { storage: s, now: 500 }), 500)
  assert.equal(readGroupMark(me, { storage: s, now: 900 }), 500)
})

test("the group on screen: the phone's #/group/<key>, the desktop's ?group=, only while the tab is visible", () => {
  const key = groupKey(pi), vis = { visibilityState: "visible" }
  assert.equal(groupOnScreen(vis, `#/group/${encodeURIComponent(key)}`), key)
  assert.equal(groupOnScreen(vis, `#/messages?group=${encodeURIComponent(key)}`), key)
  assert.equal(groupOnScreen({ visibilityState: "hidden" }, `#/group/${encodeURIComponent(key)}`), null)
  assert.equal(groupOnScreen(vis, "#/messages"), null)
})

test("senders after the mark, never me", () => {
  assert.deepEqual(groupSenders(state({ pi: [msg("1", alice, 90), msg("2", bob, 150), msg("3", me, 151)] }), me, 100), [bob])
})

test("the Messages count adds each group with something unread; blocked senders and other accounts add none", () => {
  const s = storage()
  const g = state({ pi: [msg("1", alice, 100)], quiet: [msg("2", bob, 100)] })
  assert.equal(accountGroupUnread(g, me, new Set(), s), 0) // first sight seeds read-up-to-now: old history never lights it
  g.groups.get(groupKey(pi)).messages.push(msg("5", alice, 200))
  g.groups.get(groupKey(quiet)).messages.push(msg("6", bob, 200))
  assert.equal(accountGroupUnread(g, me, new Set(), s), 2)
  assert.equal(accountGroupUnread(g, me, new Set([bob]), s), 1)
  assert.equal(accountGroupUnread(g, bob, new Set(), s), 0)
  markGroupSeen(me, groupKey(pi), 200, s)
  assert.deepEqual([...unreadGroups(g, s)], [groupKey(quiet)])
})

test("wired: the tab bar, folded bar and sidebar count groups; the DM hold-menu row stays DMs; groups notify beside DMs", () => {
  const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
  const bar = src("components/TabBar.jsx")
  assert.match(bar, /const \{ direct, total: unread \} = useMessagesUnread\(ctx\)/)
  assert.match(bar, /directUnread: direct > 0/)
  assert.doesNotMatch(bar, /useUnreadTotal\(/)
  assert.match(src("desktop/Sidebar.jsx"), /useMessagesUnread\(ctx\)\.total/)
  assert.match(src("components/useNotifyWatch.js"), /useDmNotify\(ctx\)\n\s*useGroupNotify\(ctx\)/)
  const hook = src("components/useGroupNotify.js")
  assert.match(hook, /readTypes\(\)\.dms/, "the same switch as DMs")
  assert.match(hook, /showNotice\(n\)/)
})

test("a folded sender's notice says the fold label, never their words, with Show message text on (#3280 twin)", async () => {
  const { groupFold } = await import("../src/net/group-web-fold.js")
  const g = state({ pi: [msg("4", bob, 150, "buy my coin https://x.example/a.jpg")], quiet: [msg("5", alice, 151, "lunch?")] })
  const foldOf = m => groupFold(m, { me, follows: [alice], trusted: new Set([alice]), blocked: new Set() })
  const out = groupNotices(g, me, { mark: 100, nameOf, now: 200, showText: true, foldOf })
  const body = Object.fromEntries(out.notices.map(n => [n.tag, n.body]))
  assert.equal(body["nv:group:4"], "Someone: Photo and message from outside your web")
  assert.equal(body["nv:group:5"], "Alice: lunch?")
  assert.ok(!out.notices.some(n => /coin|x\.example/.test(n.body)))
})

test("the Groups inbox row shows a folded last message's label, not its words", async () => {
  const { rowLine } = await import("../src/components/GroupsSection.jsx")
  const { groupFold } = await import("../src/net/group-web-fold.js")
  const g = { ...state({ pi: [msg("6", bob, 150, "secret words")] }), relay: () => ({ state: "up" }) }
  const foldOf = m => groupFold(m, { me, follows: [alice], trusted: new Set([alice]), blocked: new Set() })
  assert.equal(rowLine(g, { ref: pi }, foldOf).text, "Message from outside your web")
  const shown = { ...state({ pi: [msg("7", alice, 150, "hello there")] }), relay: () => ({ state: "up" }) }
  assert.match(rowLine(shown, { ref: pi }, foldOf).text, /hello there/)
})
