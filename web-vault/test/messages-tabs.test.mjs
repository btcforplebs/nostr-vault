// Messages tabs (Logen 12-03): Direct | Groups, the tab remembered, and a dot on Groups from this browser's
// per-group read marker (components/MessagesTabs.jsx).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { groupKey, groupRef } from "../src/net/group-ref.js"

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
const { MESSAGES_TABS, savedMessagesTab, saveMessagesTab, markGroupSeen, unreadGroups } = await import("../src/components/MessagesTabs.jsx")

const store = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) } }
const me = "a".repeat(64)
const ref = groupRef("wss://groups.example.com", "study").ref, key = groupKey(ref)
const state = (messages, loaded = true) => ({ me, entries: [{ ref }], groups: new Map([[key, { messages, loaded }]]) })
const msg = (at, mine = false) => ({ id: String(at), at, mine, text: "x" })

test("the lists are DM then Groups (DM as on the iPhone and the dock's hold menu, Apple #3012)", () => {
  assert.deepEqual(MESSAGES_TABS.map(t => t.label), ["DM", "Groups"])
})

test("the tab is remembered, and anything unknown opens Direct", () => {
  const s = store()
  assert.equal(savedMessagesTab(s), "direct")
  saveMessagesTab("groups", s)
  assert.equal(savedMessagesTab(s), "groups")
  s.setItem("nv-messages-tab", "requests")
  assert.equal(savedMessagesTab(s), "direct")
  assert.equal(savedMessagesTab(null), "direct")
  assert.equal(savedMessagesTab({ getItem() { throw new Error("blocked") } }), "direct")
})

test("a group seen for the first time counts as read, but only once it has loaded", () => {
  const s = store()
  assert.equal(unreadGroups(state([msg(10)], false), s).size, 0)
  assert.equal(s.getItem(`nv-group-seen:${me}`), null, "a half-loaded group isn't seeded")
  assert.equal(unreadGroups(state([msg(10), msg(20)]), s).size, 0)
  assert.equal(JSON.parse(s.getItem(`nv-group-seen:${me}`))[key], 20)
})

test("a newer message from someone else lights the dot; looking at the chat clears it; your own doesn't light it", () => {
  const s = store()
  unreadGroups(state([msg(10)]), s)
  assert.deepEqual([...unreadGroups(state([msg(10), msg(30)]), s)], [key])
  markGroupSeen(me, key, 30, s)
  assert.equal(unreadGroups(state([msg(10), msg(30)]), s).size, 0)
  assert.equal(unreadGroups(state([msg(10), msg(30), msg(40, true)]), s).size, 0)
  markGroupSeen(me, key, 5, s)
  assert.equal(JSON.parse(s.getItem(`nv-group-seen:${me}`))[key], 30, "never moves backwards")
})

test("each account keeps its own read marker", () => {
  const s = store()
  unreadGroups(state([msg(10)]), s)
  const other = { ...state([msg(10), msg(30)]), me: "b".repeat(64) }
  assert.equal(unreadGroups(other, s).size, 0, "another account's first look seeds, it doesn't inherit")
})

test("both Messages surfaces wear the tabs: the phone screen and the desktop napplet pane", () => {
  const phone = readFileSync(new URL("../src/screens/MessagesScreen.jsx", import.meta.url), "utf8")
  const desk = readFileSync(new URL("../src/napplet/MessagesPane.jsx", import.meta.url), "utf8")
  for (const src of [phone, desk]) assert.match(src, /<MessagesTabs tab=\{tab\} onPick=\{pickTab\} unread=\{\{ direct: total > 0, groups: unreadGroups.size > 0 \}\} \/>/)
  assert.match(desk, /hidden=\{tab !== "direct"\}/, "the napplet stays up, hidden, behind Groups")
})

test("Direct | Groups is the Feed's top-left picker: a pill and a menu, where the title was (Logen 12-03)", () => {
  const tabs = readFileSync(new URL("../src/components/MessagesTabs.jsx", import.meta.url), "utf8")
  const phone = readFileSync(new URL("../src/screens/MessagesScreen.jsx", import.meta.url), "utf8")
  // The Feed picker's own classes, so the two look the same (feeds.css) and fold the same on a phone (chrome-fold.css).
  for (const c of ["feed-mode-menu", "feed-mode-pill", "feed-mode-icon", "feed-mode-name", "feed-mode-chevron", "feed-mode-list"]) assert.match(tabs, new RegExp(`class="${c}[ "]`), c)
  assert.match(tabs, /"menuitemradio"/)
  assert.doesNotMatch(tabs, /class="segmented/, "no longer a segmented bar under the header")
  // In the header, first after the Requests back link, in place of the Messages title; Requests keeps its title.
  const head = phone.slice(phone.indexOf("<header class={showRequests"), phone.indexOf("</header>"))
  assert.match(head, /showRequests \? <h2>Requests<\/h2> : <MessagesTabs /)
  assert.doesNotMatch(phone, /<h2>\{showRequests \? "Requests" : "Messages"\}<\/h2>/)
  assert.equal(phone.split("<MessagesTabs ").length - 1, 1, "drawn once, in the header")
  assert.match(head, /"screen-head dm-head feed-head"/, "the Feed header's look")
})
