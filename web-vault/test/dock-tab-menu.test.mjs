// The tab bar's hold menus (components/DockTabMenu.jsx, Logen 12-03), the iPhone's DockTabMenus rows: Feed's feeds,
// Messages' DM + joined groups with unread dots, WoT's layers + unlocked hops with Search on top past a line, the Vault's
// pages. Closest to the finger first. Also the WoT page's ?layer= address the menu opens it with.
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
const { dockRows, offeredLayers, vaultNow, goTo, DOCK_MENU_TABS, MESSAGES_RESET, THUMB_TABS, thumbLeft, withThumbX } = await import("../src/components/DockTabMenu.jsx")
const { asksLayer, spendLayer, wotLayerShown, noteWotLayer, wotLayerToOpen } = await import("../src/screens/wot-find.js")

const ids = rows => rows.map(r => r.id)

test("the four tabs with a menu; Profile keeps the account menu", () => {
  assert.deepEqual(DOCK_MENU_TABS, ["feed", "messages", "wot", "vault"])
})

test("Feed: the starred feeds in order, each opening #/feed?feed=, the one shown ticked, then More feeds", () => {
  const rows = dockRows("feed", { feeds: [{ id: "following", label: "Following" }, { id: "popular", label: "Popular" }, { id: "articles", label: "Articles" }], feedNow: "popular" })
  assert.deepEqual(ids(rows), ["following", "popular", "articles", "more-feeds"])
  assert.deepEqual(rows.map(r => r.href), ["#/feed?feed=following", "#/feed?feed=popular", "#/feed?feed=articles", "#/feed?feeds=more"])
  assert.deepEqual(rows.map(r => !!r.current), [false, true, false, false])
  assert.ok(rows.every(r => typeof r.icon === "string" && r.icon.length))
})

test("Messages: DM first, then each group by name with its own dot", () => {
  const groups = [{ ref: { relay: "wss://g.example", id: "abc" }, name: "Pi club", unread: true }, { ref: { relay: "wss://g.example", id: "def" }, name: "Quiet", unread: false }]
  const rows = dockRows("messages", { showing: null, directUnread: false, groups })
  assert.deepEqual(rows.map(r => r.title), ["DM", "Pi club", "Quiet"])
  assert.deepEqual(rows.map(r => r.unread), [false, true, false])
  assert.equal(rows[0].href, "#/messages")
  assert.equal(rows[0].tab, "direct", "DM shows the Direct list")
  assert.ok(rows[1].href.startsWith("#/group/"), rows[1].href)
  assert.notEqual(rows[1].href, rows[2].href)
  assert.ok(rows.every(r => !r.current), "not on Messages: nothing ticked")
})

test("Messages: DM is ticked only while Messages shows the Direct list, and dotted while a DM is unread", () => {
  assert.equal(dockRows("messages", { showing: "direct", directUnread: true })[0].current, true)
  assert.equal(dockRows("messages", { showing: "direct", directUnread: true })[0].unread, true)
  assert.equal(dockRows("messages", { showing: "groups" })[0].current, false)
  assert.deepEqual(ids(dockRows("messages", {})), ["direct"], "no groups joined: DM alone")
})

test("WoT: the offered layers, then Search last (on top) with a line under it", () => {
  const rows = dockRows("wot", { layers: [["everyone", "Everyone"], ["following", "Following"], ["hop3", "Hop 3"]], layerNow: "following" })
  assert.deepEqual(ids(rows), ["layer:everyone", "layer:following", "layer:hop3", "search"])
  assert.deepEqual(rows.map(r => r.href), ["#/wot?layer=everyone", "#/wot?layer=following", "#/wot?layer=hop3", "#/wot?find=1"])
  assert.deepEqual(rows.map(r => !!r.current), [false, true, false, false])
  assert.equal(rows.at(-1).dividerBelow, true)
})

test("WoT: greyed hops are left out; a desktop rank's rings unlock theirs", () => {
  const none = offeredLayers({ source: "invite", rings: [{ hop: 3 }, { hop: 4 }, { hop: 5 }] })
  assert.deepEqual(none.map(([id]) => id), ["everyone", "following", "close"])
  const ranked = offeredLayers({ source: "ranked", rings: [{ hop: 3 }, { hop: 4 }] })
  assert.deepEqual(ranked.map(([id]) => id), ["everyone", "following", "close", "hop3", "hop4"])
})

test("Vault: Vault first, then its lists, Bookmarks, Emoji and Notifications; the page shown ticked, Vault dotted on news", () => {
  const rows = dockRows("vault", { vaultNow: "media", vaultNews: true })
  assert.deepEqual(ids(rows), ["activity", "notes", "articles", "highlights", "media", "likes", "zaps", "followers", "bookmarks", "emoji", "notifications"])
  assert.equal(rows.find(r => r.current).id, "media")
  assert.deepEqual(rows.filter(r => r.unread).map(r => r.id), ["activity"])
  assert.equal(rows[1].href, "#/vault/notes")
  assert.equal(rows.at(-1).href, "#/notifications")
  assert.ok(rows.every(r => typeof r.icon === "string" && r.icon.length), "every page has an icon")
})

test("Vault: which page is shown, from the address, else where the tab was left", () => {
  assert.equal(vaultNow("#/vault/zaps", "notes"), "zaps")
  assert.equal(vaultNow("#/bookmarks", "notes"), "bookmarks")
  assert.equal(vaultNow("#/emoji/sets", null), "emoji")
  assert.equal(vaultNow("#/feed", "notes"), "notes")
  assert.equal(vaultNow("#/vault/bogus", "nope"), "activity")
})

test("a pick goes to the row's address; the same address again still re-opens it", () => {
  const loc = { hash: "#/feed" }
  goTo({ href: "#/vault/notes" }, loc)
  assert.equal(loc.hash, "#/vault/notes")
  const fired = []
  const was = globalThis.dispatchEvent
  globalThis.dispatchEvent = e => { fired.push(e.type); return true }
  globalThis.HashChangeEvent ??= class extends Event {}
  try { goTo({ href: "#/vault/notes" }, loc) } finally { globalThis.dispatchEvent = was }
  assert.deepEqual(fired, ["hashchange"])
})

test("WoT ?layer=: read from the address, then taken out of it", () => {
  assert.equal(asksLayer("#/wot?layer=following"), "following")
  assert.equal(asksLayer("#/wot"), null)
  assert.equal(asksLayer("#/feed?layer=following"), null)
  const loc = { hash: "#/wot?layer=hop3" }, calls = []
  const hist = { state: null, replaceState: (_s, _t, url) => { calls.push(url); loc.hash = url } }
  assert.equal(spendLayer(loc, hist), "hop3")
  assert.deepEqual(calls, ["#/wot"])
  assert.equal(spendLayer(loc, hist), null, "spent once")
  noteWotLayer("close")
  assert.equal(wotLayerShown(), "close")
})

test("a Messages pick clears the Messages search; other picks don't ask", () => {
  const fired = []
  const was = globalThis.dispatchEvent
  globalThis.dispatchEvent = e => { fired.push(e.type); return true }
  globalThis.localStorage ??= { getItem: () => null, setItem: () => {} }
  try {
    goTo({ id: "direct", tab: "direct", href: "#/messages" }, { hash: "#/feed" })
    goTo({ id: "group:abc", href: "#/group/abc" }, { hash: "#/feed" })
    goTo({ id: "notes", href: "#/vault/notes" }, { hash: "#/feed" })
  } finally { globalThis.dispatchEvent = was }
  assert.deepEqual(fired, [MESSAGES_RESET, MESSAGES_RESET])
  assert.equal(MESSAGES_RESET, "nv:messages-reset")
  const screen = readFileSync(new URL("../src/screens/MessagesScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /addEventListener\("nv:messages-reset", clear\)/, "Messages listens and clears its query")
})

test("WoT tick: the shown layer on the WoT tab, Everyone elsewhere (the page opens fresh on Everyone)", () => {
  noteWotLayer("following")
  assert.equal(wotLayerToOpen("wot"), "following")
  assert.equal(wotLayerToOpen("feed"), "everyone")
  const rows = dockRows("wot", { layers: [["everyone", "Everyone"], ["following", "Following"]], layerNow: wotLayerToOpen("feed") })
  assert.deepEqual(rows.filter(r => r.current).map(r => r.id), ["layer:everyone"])
  noteWotLayer("everyone")
})

test("the open menu's state lives in its own child, so the bar doesn't redraw on open or close", () => {
  const src = readFileSync(new URL("../src/components/DockTabMenu.jsx", import.meta.url), "utf8")
  const hook = src.slice(src.indexOf("export function useDockMenus"), src.indexOf("function DockMenuHost"))
  assert.doesNotMatch(hook, /useState/, "useDockMenus holds no state of its own")
  assert.match(src, /function DockMenuHost\(\{ bind[^]*?useState\(null\)[^]*?bind\.current = setOpen/)
})

// Messages and WoT open under the finger (Logen 12-06, Apple #3184, Android #3185): middle on the pointer's x, 12 px
// from both edges, centred when too wide. Profile, Feed and Vault keep their places.
test("thumb menus: only Messages and WoT", () => {
  assert.deepEqual([...THUMB_TABS].sort(), ["messages", "wot"])
})

test("thumb placement: centred on the finger", () => {
  assert.equal(thumbLeft(200, 260, 390), 70)
  assert.equal(thumbLeft(195, 260, 390), 65)
})

test("thumb placement: clamps 12 px from the left edge", () => {
  assert.equal(thumbLeft(60, 260, 390), 12)
  assert.equal(thumbLeft(0, 260, 390), 12)
  assert.equal(thumbLeft(142, 260, 390), 12, "exactly at the clamp")
})

test("thumb placement: clamps 12 px from the right edge", () => {
  assert.equal(thumbLeft(380, 260, 390), 390 - 12 - 260)
  assert.equal(thumbLeft(390, 260, 390), 118)
  assert.equal(thumbLeft(248, 260, 390), 118, "exactly at the clamp")
})

test("thumb placement: a menu wider than the viewport less margins sits in the middle", () => {
  assert.equal(thumbLeft(10, 300, 320), 10)
  assert.equal(thumbLeft(310, 300, 320), 10)
  assert.equal(thumbLeft(100, 296, 320), 12, "exactly fits: both margins")
})

test("thumb placement: a custom margin", () => {
  assert.equal(thumbLeft(0, 100, 400, 20), 20)
  assert.equal(thumbLeft(400, 100, 400, 20), 280)
})

test("the hold notes the pointer's x before its own handler runs (the menu opens from inside it)", () => {
  const into = { current: null }, seen = []
  const h = withThumbX({ onPointerDown: () => seen.push(["down", into.current]), onPointerMove: () => seen.push(["move", into.current]),
    onContextMenu: () => seen.push(["ctx", into.current]), onPointerUp: () => seen.push(["up", into.current]) }, into)
  h.onPointerDown({ clientX: 40 }); h.onPointerMove({ clientX: 55 }); h.onContextMenu({ clientX: 70 }); h.onPointerUp({ clientX: 99 })
  assert.deepEqual(seen, [["down", 40], ["move", 55], ["ctx", 70], ["up", 70]])
})

// ── Room (17 groups ran off the top, Logen 2026-12-06; Apple #3194) ──
const { ALL_GROUPS_ID, MORE_FEEDS_ID, fittingGroups, menuRows, MENU_CHROME, MENU_ROW } = await import("../src/components/DockTabMenu.jsx")
const many = (n, unread = []) => Array.from({ length: n }, (_, i) => ({ ref: { relay: "wss://g.example", id: `g${i}` }, name: `G${i}`, unread: unread.includes(i) }))

test("every group shows when they fit", () => {
  assert.deepEqual(dockRows("messages", { groups: many(5), maxRows: 6 }).map(r => r.title), ["DM", "G0", "G1", "G2", "G3", "G4"])
})

test("too many groups end with All groups and never pass the cap", () => {
  const rows = dockRows("messages", { groups: many(17), maxRows: 8 })
  assert.equal(rows.length, 8)
  assert.equal(rows[0].id, "direct")
  assert.equal(rows.at(-1).id, ALL_GROUPS_ID)
  assert.deepEqual(rows.slice(1, -1).map(r => r.title), ["G0", "G1", "G2", "G3", "G4", "G5"])
  assert.equal(rows.at(-1).unread, false)
  assert.equal(rows.at(-1).tab, "groups", "opens the Groups list")
  assert.equal(rows.at(-1).href, "#/messages")
})

test("unread groups are kept first in list order", () => {
  assert.deepEqual(dockRows("messages", { groups: many(17, [3, 15, 16]), maxRows: 5 }).map(r => r.title), ["DM", "G3", "G15", "G16", "All groups"])
  assert.deepEqual(fittingGroups(many(3), 3).map(g => g.name), ["G0", "G1", "G2"])
})

test("All groups carries the dot of a group left out", () => {
  const rows = dockRows("messages", { groups: many(17, [1, 2, 9]), maxRows: 4 })
  assert.deepEqual(rows.map(r => r.title), ["DM", "G1", "G2", "All groups"])
  assert.equal(rows.at(-1).unread, true)
})

test("All groups switches Messages to Groups and clears its search", () => {
  const fired = []
  const was = globalThis.dispatchEvent
  globalThis.dispatchEvent = e => { fired.push(e.type); return true }
  const store = {}
  globalThis.localStorage ??= { getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v } }
  try {
    const row = dockRows("messages", { groups: many(4), maxRows: 3 }).at(-1)
    const loc = { hash: "#/group/x" }
    goTo(row, loc)
    assert.equal(loc.hash, "#/messages")
  } finally { globalThis.dispatchEvent = was }
  assert.ok(fired.includes(MESSAGES_RESET))
})

test("menu rows that fit the room", () => {
  // iPhone-size viewport: tab top ~780 px, 8 px gap, 47 px safe top -> 725 px.
  assert.equal(menuRows(725), 15)
  assert.equal(menuRows(MENU_ROW * 3 + MENU_CHROME), 3)
  assert.equal(menuRows(0), 3)
  assert.equal(menuRows(Infinity), Infinity)
})

test("Feed: More feeds is the last row, ticked when the feed shown is not starred (Logen 2026-12-09)", () => {
  const feeds = [["following", "Following"], ["discovery", "Discover"], ["popular", "Popular"], ["media", "Media"], ["reels", "diVines"], ["live", "Live"]].map(([id, label]) => ({ id, label }))
  const rows = dockRows("feed", { feeds, feedNow: "catchup" })
  assert.equal(rows.length, 7)
  assert.deepEqual({ ...rows.at(-1), icon: "" }, { id: MORE_FEEDS_ID, title: "More feeds", icon: "", href: "#/feed?feeds=more", current: true })
  assert.equal(dockRows("feed", { feeds, feedNow: "media" }).at(-1).current, false)
})
