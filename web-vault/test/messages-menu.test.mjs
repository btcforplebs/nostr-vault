// Messages' top bar (Logen 079b2e26 + 82a62fad; web twin of Apple #3012): the top-left menu lists DM, each joined group
// with its red dot, then All groups; search sits behind a magnifier and shows only once tapped.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { ALL_GROUPS_ROW, groupHref, menuGroups, messagesMenuRows } from "../src/components/messages-menu.js"

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const a = groupRef("wss://groups.example.com", "study").ref, b = groupRef("wss://groups.example.com", "garden").ref
const state = { me: "a".repeat(64), entries: [{ ref: a, name: "old name" }, { ref: b }], groups: new Map([[groupKey(a), { info: { name: "Study club" } }]]) }

test("groups come in the Groups list's order, named from their 39000, else the list's name, else the id", () => {
  const gs = menuGroups(state, { unread: new Set([groupKey(b)]), mutes: {} })
  assert.deepEqual(gs.map(g => [g.name, g.unread, g.muted]), [["Study club", false, false], ["garden", true, false]])
  assert.deepEqual(menuGroups({ ...state, groups: new Map() }, { unread: new Set(), mutes: {} }).map(g => g.name), ["old name", "garden"])
  assert.deepEqual(menuGroups(null, { unread: new Set(), mutes: {} }), [])
})

test("DM first, then each group, then All groups; red dots from DM unread and each group's unread", () => {
  const rows = messagesMenuRows({ tab: "direct", directUnread: true, groups: menuGroups(state, { unread: new Set([groupKey(b)]), mutes: {} }) })
  assert.deepEqual(rows.map(r => r.label), ["DM", "Study club", "garden", "All groups"])
  assert.deepEqual(rows.map(r => r.unread), [true, false, true, false])
  assert.equal(rows[0].tab, "direct")
  assert.equal(rows.at(-1).id, ALL_GROUPS_ROW)
  assert.equal(rows.at(-1).tab, "groups", "All groups keeps the Groups list (and Join a group) reachable")
  assert.equal(rows[2].href, groupHref(b))
  assert.equal(rows[2].href, `#/group/${encodeURIComponent(groupKey(b))}`, "the address the Groups list and dock menu open")
})

test("the shown list is ticked; a group row never is", () => {
  const groups = menuGroups(state, { unread: new Set(), mutes: {} })
  assert.deepEqual(messagesMenuRows({ tab: "direct", groups }).map(r => !!r.current), [true, false, false, false])
  assert.deepEqual(messagesMenuRows({ tab: "groups", groups }).map(r => !!r.current), [false, false, false, true])
})

test("a group muted here wears the bell-slash, never the red dot", () => {
  const groups = menuGroups(state, { unread: new Set([groupKey(a), groupKey(b)]), mutes: { [groupKey(a)]: { mode: "muted" }, [groupKey(b)]: { mode: "mentions" } } })
  const rows = messagesMenuRows({ tab: "direct", groups })
  assert.deepEqual(rows.slice(1, 3).map(r => [r.muted, r.unread]), [[true, false], [false, true]])
})

test("no groups: DM and All groups only", () => {
  assert.deepEqual(messagesMenuRows({ tab: "direct" }).map(r => r.label), ["DM", "All groups"])
})

test("the pill's menu draws these rows: a pick shows a list or opens the group; red dot and bell-slash drawn", () => {
  const tabs = src("components/MessagesTabs.jsx")
  assert.match(tabs, /messagesMenuRows\(\{ tab: shown\.id, directUnread: unread\.direct, groups: menuGroups\(g\) \}\)/)
  assert.match(tabs, /if \(row\.tab\) onPick\(row\.tab\)\s*\n\s*else location\.hash = row\.href/)
  assert.match(tabs, /class="messages-menu-dot"/)
  assert.match(tabs, /class="messages-menu-muted"/)
  assert.match(tabs, /onGroups\(f\), b = onGroupSeen\(f\), c = onGroupMute\(f\)/, "dots stay live while the menu is open")
  assert.match(src("styles/messages-menu.css"), /\.messages-menu-dot \{[^}]*background: var\(--danger\)/, "the dot is red")
})

test("search is behind a magnifier: no field until it is tapped; Cancel clears and closes", () => {
  const ms = src("screens/MessagesScreen.jsx"), toggle = src("screens/MessagesSearchToggle.jsx")
  assert.doesNotMatch(ms, /<MessagesSearch /, "the field is no longer always on screen")
  assert.match(ms, /\{searching && canSearch && searchBar\}/)
  const head = ms.slice(ms.indexOf("<header class={showRequests"), ms.indexOf("</header>"))
  assert.match(head, /<MessagesSearchButton open=\{searching\} onOpen=\{\(\) => setSearching\(true\)\}/, "the magnifier sits in the header, top right")
  assert.match(head, /\{canSearch && <MessagesSearchButton/, "not over an empty list")
  assert.match(toggle, /const close = \(\) => \{ onInput\(""\); onClose\(\) \}/)
  assert.match(toggle, />Cancel<\/button>/)
  assert.match(toggle, /querySelector\("input"\)\?\.focus\(\)/, "focused as it opens")
  assert.match(ms, /const clear = \(\) => \{ setQuery\(""\); setSearching\(false\) \}/, "a dock pick puts it away")
})

test("the round search button leaves its icon the whole circle: no button padding, no 44px floor", () => {
  const rule = src("styles/dms.css").match(/^\.dm-requests-btn \{[^}]*\}/m)[0]
  assert.match(rule, /width: 40px; height: 40px; min-height: 0; padding: 0;/)
})
