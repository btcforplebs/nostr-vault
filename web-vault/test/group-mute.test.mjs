// Per-group mute (Logen 12-07; RESEARCH NV_GROUP_MUTE_CHECK §3 Web): net/group-mute.js keeps On / Mentions only /
// Mute 1h / 8h / until turned back on in this browser (localStorage, Android's keys and values, nothing signed). A muted group
// raises no browser notice and leaves the Messages count, the Groups tab dot and the dock's dots; its row keeps a grey
// dot and a bell-slash. Also: a muted word now keeps a group message from raising a notice, as on Apple.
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
const { groupMute, groupMutes, setGroupMute, mentionsMe, mayAlert, loudGroups, muteLabel, choiceOf, onGroupMute, encodeMute, decodeMute, storeTail, keyOfTail, MUTE_CHOICES, HOUR } = await import("../src/net/group-mute.js")
const { groupNotices } = await import("../src/net/group-notify.js")
const { accountGroupUnread } = await import("../src/components/useUnreadTotal.js")
const { unreadGroups } = await import("../src/net/group-seen.js")
const { groupKey, groupMessage } = await import("../src/net/group-ref.js")
const { muteSet } = await import("../src/net/blocks.js")
const { npubEncode, nprofileEncode } = await import("nostr-tools/nip19")

const me = "a".repeat(64), alice = "b".repeat(64), bob = "c".repeat(64)
const storage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), key: i => [...m.keys()][i] ?? null, get length() { return m.size }, m } }
const pi = { relay: "wss://g.example", id: "pi" }, quiet = { relay: "wss://g.example", id: "quiet" }
const PI = groupKey(pi), QUIET = groupKey(quiet)
const msg = (id, from, at, text = "hi", ps = []) => ({ id, from, at, text, ps, mine: from === me })
const state = byGroup => ({
  me,
  entries: [{ ref: pi, name: "pi" }, { ref: quiet, name: "quiet" }],
  groups: new Map([[PI, { loaded: true, info: { name: "Pi club" }, messages: byGroup.pi ?? [] }], [QUIET, { loaded: true, info: null, messages: byGroup.quiet ?? [] }]]),
})

test("the five choices, in the plan's order", () => {
  assert.deepEqual(MUTE_CHOICES.map(c => c.label), ["On", "Mentions only", "Mute for 1 hour", "Mute for 8 hours", "Mute until I turn it back on"])
})

test("stored as Android stores it: one key per account and group, MUTED:<s> / MUTED: / MENTIONS:; On removes it", () => {
  const s = storage(), k = g => `nv-group-mute:${me}:wss://g.example|${g}`
  assert.deepEqual(groupMute(me, PI, { storage: s }), { mode: "on" })
  setGroupMute(me, PI, "forever", { storage: s })
  assert.equal(s.getItem(k("pi")), "MUTED:")
  assert.deepEqual(groupMute(me, PI, { storage: s }), { mode: "muted" })
  assert.deepEqual(groupMute(alice, PI, { storage: s }), { mode: "on" }, "another account sees none")
  setGroupMute(me, QUIET, "mentions", { storage: s })
  assert.equal(s.getItem(k("quiet")), "MENTIONS:")
  setGroupMute(alice, QUIET, "forever", { storage: s })
  s.setItem("nv-group-seen:" + me, "{}")
  assert.deepEqual(groupMutes(me, { storage: s }), { [PI]: { mode: "muted" }, [QUIET]: { mode: "mentions" } })
  setGroupMute(me, PI, "8h", { storage: s, at: 1796642460 })
  assert.equal(s.getItem(k("pi")), `MUTED:${1796642460 + 8 * HOUR}`)
  setGroupMute(me, PI, "on", { storage: s })
  assert.equal(s.getItem(k("pi")), null)
  assert.deepEqual(groupMutes(me, { storage: s }), { [QUIET]: { mode: "mentions" } })
})

test("encode / decode match Android's GroupMuteRule (same strings both ways; unreadable -> null)", () => {
  assert.equal(encodeMute({ mode: "muted", until: 1796642460 }), "MUTED:1796642460")
  assert.equal(encodeMute({ mode: "muted" }), "MUTED:")
  assert.equal(encodeMute({ mode: "mentions" }), "MENTIONS:")
  assert.equal(encodeMute({ mode: "on" }), null)
  assert.deepEqual(decodeMute("MUTED:1796642460"), { mode: "muted", until: 1796642460 })
  assert.deepEqual(decodeMute("ON:"), { mode: "on" })
  for (const raw of [null, "", "MUTED", "LOUD:", "MUTED:soon", "muted:", "MUTED:-5"]) assert.equal(decodeMute(raw), null, String(raw))
  assert.equal(storeTail("wss://g.example'pi"), "wss://g.example|pi")
  assert.equal(keyOfTail("wss://g.example|pi"), "wss://g.example'pi")
  assert.equal(storeTail("noquote"), null)
})

test("a timed mute lapses on its own: muted before `until`, On from then, with no timer", () => {
  const s = storage()
  setGroupMute(me, PI, "1h", { storage: s, at: 1000 })
  assert.deepEqual(groupMute(me, PI, { storage: s, at: 1000 + HOUR - 1 }), { mode: "muted", until: 1000 + HOUR })
  assert.deepEqual(groupMute(me, PI, { storage: s, at: 1000 + HOUR }), { mode: "on" })
  setGroupMute(me, PI, "8h", { storage: s, at: 1000 })
  assert.equal(groupMute(me, PI, { storage: s, at: 1000 + 8 * HOUR - 1 }).until, 1000 + 8 * HOUR)
  assert.deepEqual(groupMutes(me, { storage: s, at: 1000 + 8 * HOUR }), {}, "a lapsed mute leaves the list")
})

test("the ticked choice: 1 hour while at most an hour is left, else 8 hours (Android isChoice)", () => {
  assert.equal(choiceOf({ mode: "on" }, { at: 0 }), "on")
  assert.equal(choiceOf({ mode: "mentions" }, { at: 0 }), "mentions")
  assert.equal(choiceOf({ mode: "muted" }, { at: 0 }), "forever")
  assert.equal(choiceOf({ mode: "muted", until: HOUR }, { at: 0 }), "1h")
  assert.equal(choiceOf({ mode: "muted", until: HOUR + 1 }, { at: 0 }), "8h")
  assert.equal(choiceOf({ mode: "muted", until: 10 }, { at: 10 }), "on", "lapsed")
})

test("anything stored that isn't understood reads as On (a lost mute shows; it never hides)", () => {
  for (const raw of ["not json", "[]", "LOUD:", "MUTED:soon"]) {
    const s = storage(); s.setItem(`nv-group-mute:${me}:wss://g.example|pi`, raw)
    assert.deepEqual(groupMute(me, PI, { storage: s }), { mode: "on" }, raw)
    assert.deepEqual(groupMutes(me, { storage: s }), {}, raw)
  }
})

test("a change tells its listeners; an unknown choice changes nothing", () => {
  const s = storage(); let n = 0
  const off = onGroupMute(() => n++)
  setGroupMute(me, PI, "mentions", { storage: s })
  setGroupMute(me, PI, "louder", { storage: s })
  off()
  setGroupMute(me, PI, "on", { storage: s })
  assert.equal(n, 1)
})

test("the Notifications line says the setting in words", () => {
  assert.equal(muteLabel({ mode: "on" }), "On")
  assert.equal(muteLabel({ mode: "mentions" }), "Mentions only")
  assert.equal(muteLabel({ mode: "muted" }), "Muted")
  assert.equal(muteLabel({ mode: "muted", until: 1000 + 23 * 60 - 30 }, { at: 1000 }), "Muted for 23 min")
  assert.equal(muteLabel({ mode: "muted", until: 1000 + HOUR }, { at: 1000 }), "Muted for 1 h")
  assert.equal(muteLabel({ mode: "muted", until: 1000 + 8 * HOUR }, { at: 1000 }), "Muted for 8 h")
  assert.equal(muteLabel({ mode: "muted", until: 1000 }, { at: 1000 }), "On", "lapsed")
})

test("a mention is a p tag naming me, or nostr:npub / nprofile of me in the text; someone else's is not", () => {
  assert.ok(mentionsMe(msg("1", alice, 1, "hey", [me]), me))
  assert.ok(mentionsMe(msg("1", alice, 1, `hey nostr:${npubEncode(me)} look`), me))
  assert.ok(mentionsMe(msg("1", alice, 1, `nostr:${nprofileEncode({ pubkey: me, relays: [] })}`), me))
  assert.ok(!mentionsMe(msg("1", alice, 1, `nostr:${npubEncode(bob)}`, [bob]), me))
  assert.ok(!mentionsMe(msg("1", alice, 1, "nostr:npub1broken"), me))
})

test("a group message carries its p tags as `ps` (what Mentions only reads)", () => {
  const ev = { kind: 9, id: "e".repeat(64), pubkey: alice, created_at: 5, content: "hi", tags: [["h", "pi"], ["p", me.toUpperCase()], ["p", "nope"]] }
  assert.deepEqual(groupMessage(ev, pi, me).ps, [me])
})

test("notices: a muted group raises none; Mentions only raises only a mention; a lapsed mute raises again", () => {
  const g = state({ pi: [msg("1", alice, 120)], quiet: [msg("2", alice, 121), msg("3", bob, 122, "ping", [me])] })
  const base = { mark: 100, now: 200 }
  assert.deepEqual(groupNotices(g, me, base).notices.map(n => n.tag), ["nv:group:3", "nv:group:2", "nv:group:1"], "control: all three without a mute")
  const out = groupNotices(g, me, { ...base, mutes: { [PI]: { mode: "muted" }, [QUIET]: { mode: "mentions" } } })
  assert.deepEqual(out.notices.map(n => n.tag), ["nv:group:3"])
  assert.equal(out.mark, 122, "muted messages still move the mark, so unmuting never replays them")
  const s = storage()
  setGroupMute(me, PI, "1h", { storage: s, at: 100 })
  assert.equal(groupNotices(g, me, { ...base, mutes: groupMutes(me, { storage: s, at: 150 }) }).notices.length, 2)
  assert.equal(groupNotices(g, me, { ...base, mutes: groupMutes(me, { storage: s, at: 100 + HOUR }) }).notices.length, 3)
})

test("parity: a muted word keeps a group message from raising a notice (whole-word rule, as Apple)", () => {
  const g = state({ pi: [msg("1", alice, 120, "Spoilers for the finale"), msg("2", alice, 121, "spoilersport")] })
  const blocked = muteSet([], [["word", "spoilers"]])
  assert.equal(groupNotices(g, me, { mark: 100, now: 200 }).notices.length, 2, "control")
  assert.deepEqual(groupNotices(g, me, { mark: 100, now: 200, blocked }).notices.map(n => n.tag), ["nv:group:2"])
  assert.deepEqual(mayAlert({}, PI, msg("x", alice, 1), me), true)
})

test("the Messages count and dots leave muted groups out; the row's own unread keeps them; Mentions only counts", () => {
  const s = storage()
  const g = state({ pi: [msg("1", alice, 100)], quiet: [msg("2", bob, 100)] })
  accountGroupUnread(g, me, new Set(), s) // first sight seeds read-up-to-now
  g.groups.get(PI).messages.push(msg("5", alice, 200))
  g.groups.get(QUIET).messages.push(msg("6", bob, 200))
  assert.equal(accountGroupUnread(g, me, new Set(), s), 2, "control")
  setGroupMute(me, PI, "forever", { storage: s })
  assert.equal(accountGroupUnread(g, me, new Set(), s), 1)
  assert.equal(unreadGroups(g, s).size, 2, "the row still knows it has something new")
  setGroupMute(me, QUIET, "mentions", { storage: s })
  assert.equal(accountGroupUnread(g, me, new Set(), s), 1)
  assert.deepEqual([...loudGroups(new Set([PI, QUIET]), { [PI]: { mode: "muted" } })], [QUIET])
})

test("wired: notices, count, Groups tab dot, dock rows, row and info controls all read the mute", () => {
  const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
  assert.match(src("components/useGroupNotify.js"), /mutes: groupMutes\(me\)/)
  assert.match(src("components/useUnreadTotal.js"), /onGroupMute\(bump\)/)
  assert.match(src("components/DockTabMenu.jsx"), /loudGroups\(unreadGroups\(g\), groupMutes\(g\.me\)\)/)
  for (const f of ["screens/MessagesScreen.jsx", "napplet/MessagesPane.jsx"]) {
    assert.match(src(f), /useLoudUnreadGroups\((useGroups\(\)|g)\)/, f)
    assert.doesNotMatch(src(f), /useUnreadGroups\(/, f)
  }
  const row = src("components/GroupsSection.jsx")
  assert.match(row, /useUnreadGroups\(g\)/, "the rows keep every unread group")
  assert.match(row, /group-muted/)
  assert.match(row, /onContextMenu/)
  assert.match(row, /<GroupMuteMenu /)
  assert.match(src("screens/groups/GroupManage.jsx"), /<GroupMuteMenu [^>]*variant="info"/)
  const css = src("styles/groups.css")
  assert.match(css, /\.group-muted \.dm-dot \{ background: var\(--text-2\)/, "a muted row's dot is grey")
})
