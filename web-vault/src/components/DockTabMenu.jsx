// The tab bar's hold-and-slide menus on Feed, Messages, WoT and Vault (Logen 12-03), as on the iPhone's dock
// (Models/DockTabMenus.swift, Shell/FeedHoldPicker.swift, Shell/VaultTabHoldItem.swift): press a tab and hold, or slide
// up from it, and the tab's places open above it; slide onto one and let go to go there. A tap is still the tab.
//   Feed: the starred feeds in the reader's order (More feeds), then a More feeds row that opens every feed.
//   Messages: DM, then each joined group by name, a red dot on each with something unread.
//   WoT: the globe menu's layers and each unlocked hop, then Search on top, past a line.
//   Vault: the Vault pill's pages, Vault first.
// The first row sits right above the finger, the last on top. The gesture, look and timing are the avatar's
// (AccountSwitch.jsx holdHandlers and .account-switch): rows are found by the same selector, so a slide marks them.
// Picks go through addresses the screens already take (#/feed?feed=, #/vault/<mode>, #/group/<key>, #/wot?layer=, #/wot?find=1).
import { createPortal } from "preact/compat"
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { holdHandlers } from "./AccountSwitch.jsx"
import { FEED_ICON, LIST_ICON } from "./FeedPickerMenu.jsx"
import { TAB_ICON, savedMessagesTab, setMessagesTab, unreadGroups } from "./MessagesTabs.jsx"
import { getGroups, onGroups } from "../net/groups.js"
import { WotIcon } from "../screens/wot-icons.jsx"
import { ICONS as VAULT_ICONS } from "../screens/vault-ui.jsx"
import { BOOKMARKS_PAGE, EMOJI_PAGE, NOTIFICATIONS_PAGE } from "../screens/VaultPagesMenu.jsx"
import { wotLayerToOpen } from "../screens/wot-find.js"
import { feedList, loadChoice, loadMenu, visibleFeeds } from "../net/feeds.js"
import { MORE_FEEDS, MORE_FEEDS_HREF } from "../net/feed-stars.js"
import { MODES, keptVault } from "../net/vault-lists.js"
import { LAYERS } from "../net/wot-pure.js"
import { HOP_LAYERS } from "../net/wot-hop-layers.js"
import { makeOuter, unlocks } from "../net/trust-map-outer.js"
import { rankCopyFor } from "../net/rank-copy-store.js"
import { groupKey } from "../net/group-ref.js"
import { getVaultUnread } from "../net/notify-watch.js"
import { groupMutes, loudGroups } from "../net/group-mute.js"
import { READERS } from "../readers/index.js"
import "../styles/account-switch.css"
import "../styles/dock-menu.css"

// GroupsSection.jsx's groupHash, without pulling its sheets into the boot bundle.
const groupHash = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

/** The tabs with a hold menu. Feed opens on the tab's left edge and Vault on its right (as the dock); Messages and WoT
 *  under the finger. */
export const DOCK_MENU_TABS = ["feed", "messages", "wot", "vault"]
const RIGHT_SIDE = new Set(["wot", "vault"])
/** Menus that open under the finger, not on their tab's side (Logen 12-06, as the phone's #3184 and Android's #3185). */
export const THUMB_TABS = new Set(["messages", "wot"])
export const THUMB_MARGIN = 12

/**
 * A thumb-centred menu's left edge, in CSS px: its middle on the finger's x when it opens, kept `margin` from both
 * viewport edges. A menu wider than the viewport less the margins sits in the middle. Pure, for the tests; the same
 * rule as DockMenuPlacement on Apple and Android.
 */
export function thumbLeft(x, width, viewport, margin = THUMB_MARGIN) {
  if (width > viewport - 2 * margin) return (viewport - width) / 2
  return Math.min(Math.max(x - width / 2, margin), viewport - margin - width)
}
const VAULT_PAGES = [...MODES.map(m => ({ id: m.id, title: m.title, href: `#/vault/${m.id}` })), BOOKMARKS_PAGE, EMOJI_PAGE, NOTIFICATIONS_PAGE]
const VAULT_ICON_OF = { bookmarks: "bookmarks", emoji: "emoji", notifications: "bell" }

/**
 * A tab's rows, closest to the finger first: [{ id, title, href, icon | wot, current, unread, dividerBelow, tab }].
 * Pure, for the tests: everything it shows is passed in.
 *   feed: { feeds: [{ id, label }], feedNow }
 *   messages: { showing: "direct" | "groups" | null (not on Messages), directUnread, groups: [{ ref, name, unread }], maxRows }
 *   wot: { layers: [[id, title]] (the ones to offer, unlocked only), layerNow }
 *   vault: { vaultNow, vaultNews }
 */
export function dockRows(tab, s = {}) {
  if (tab === "feed") {
    // The starred feeds (six at most, net/feed-stars.js), then More feeds, which opens every feed (it ran off the top).
    const feeds = s.feeds ?? []
    const rows = feeds.map(f => ({ id: f.id, title: f.label, icon: FEED_ICON[f.id] ?? LIST_ICON, href: `#/feed?feed=${encodeURIComponent(f.id)}`, current: f.id === s.feedNow }))
    rows.push({ id: MORE_FEEDS_ID, title: MORE_FEEDS, icon: MORE_ICON, href: MORE_FEEDS_HREF, current: !!s.feedNow && !feeds.some(f => f.id === s.feedNow) })
    return rows
  }
  if (tab === "messages") {
    const groups = s.groups ?? []
    const shown = fittingGroups(groups, (s.maxRows ?? Infinity) - 1)
    const rows = [
      // DM is marked current only on Messages: a group opens over the Groups list, which has no row here.
      { id: "direct", title: "DM", icon: TAB_ICON.direct, href: "#/messages", tab: "direct", unread: !!s.directUnread, current: s.showing === "direct" },
      ...shown.map(g => ({ id: `group:${groupKey(g.ref)}`, title: g.name, icon: TAB_ICON.groups, href: groupHash(g.ref), unread: !!g.unread })),
    ]
    // More groups than fit (about 17 ran off the top): the top row opens the Groups list and carries the dot of any
    // group left out (Apple #3194).
    if (shown.length < groups.length)
      rows.push({ id: ALL_GROUPS_ID, title: "All groups", icon: MORE_ICON, href: "#/messages", tab: "groups", unread: groups.some(g => g.unread && !shown.includes(g)) })
    return rows
  }
  if (tab === "wot")
    return [
      ...(s.layers ?? []).map(([id, title]) => ({ id: `layer:${id}`, title, wot: id, href: `#/wot?layer=${id}`, current: id === s.layerNow })),
      { id: "search", title: "Search", wot: "search", href: "#/wot?find=1", dividerBelow: true },
    ]
  if (tab === "vault")
    return VAULT_PAGES.map(p => ({ id: p.id, title: p.title, icon: VAULT_ICONS[VAULT_ICON_OF[p.id] ?? p.id], href: p.href, current: p.id === s.vaultNow,
      unread: p.id === "activity" && !!s.vaultNews }))
  return []
}

/** The Messages row that opens the Groups list, when not every group fits. */
export const ALL_GROUPS_ID = "groups"
/** The Feed row that opens More feeds. */
export const MORE_FEEDS_ID = "more-feeds"
const MORE_ICON = "M5 12h.01M12 12h.01M19 12h.01"

/**
 * The groups that fit in `room` rows, in list order: all of them when they fit, otherwise one row goes to All groups
 * and the rest are filled unread first. Apple twin MessagesDockMenu.fitting (#3194).
 */
export function fittingGroups(groups, room) {
  if (groups.length <= room) return groups
  const take = Math.max(0, room - 1)
  const kept = new Set([...groups.filter(g => g.unread), ...groups.filter(g => !g.unread)].slice(0, take))
  return groups.filter(g => kept.has(g))
}

/**
 * How many menu rows fit in `room` px (from the menu's bottom edge up to the safe area's top): rows are 44 px, inside
 * 6 px of padding and a 1 px border, 12 px clear of the top. Never fewer than 3 (DM, one group, All groups).
 * Apple twin DockMenuRoom (#3194).
 */
export const MENU_ROW = 44
export const MENU_CHROME = 6 * 2 + 1 * 2 + 12
export function menuRows(room) {
  return Math.max(3, Math.floor((room - MENU_CHROME) / MENU_ROW))
}

/** The room above a tab's menu: its bottom sits 8 px over the tab (.account-switch.above); the top is the safe area's. */
function roomAbove(tab, doc = globalThis.document) {
  const r = doc?.querySelector?.(`.tabbar [data-dock-tab="${tab}"]`)?.getBoundingClientRect?.()
  if (!r) return Infinity
  return r.top - 8 - safeTop(doc)
}

function safeTop(doc) {
  const probe = doc.createElement("div")
  probe.style.cssText = "position:fixed;visibility:hidden;padding-top:env(safe-area-inset-top)"
  doc.body.appendChild(probe)
  const px = parseFloat(globalThis.getComputedStyle?.(probe)?.paddingTop) || 0
  probe.remove()
  return px
}

/** The web's layers plus each hop a desktop Vault's rank has unlocked here (greyed hops are left out, as on the phone). */
export function offeredLayers(outer) {
  return [...LAYERS.map(([id, title]) => [id, title]), ...HOP_LAYERS.filter(([, , hop]) => unlocks(outer, hop)).map(([id, title]) => [id, title])]
}

/** The Vault page on screen, else the list the Vault tab was left on, else Vault. */
export function vaultNow(hash = "", kept = null) {
  const page = /^#\/(bookmarks|emoji|notifications)(?:[/?]|$)/.exec(hash)?.[1]
  if (page) return page
  const mode = /^#\/vault\/([a-z]+)/.exec(hash)?.[1]
  if (MODES.some(m => m.id === mode)) return mode
  return MODES.some(m => m.id === kept) ? kept : "activity"
}

/** Messages hears this when a Messages row is picked, and clears its search: a pick asks for that list whole. */
export const MESSAGES_RESET = "nv:messages-reset"

/** Goes to a picked row. An address already showing still re-opens it (a Vault page switched in place since). */
export function goTo(row, loc = globalThis.location) {
  if (row.tab) setMessagesTab(row.tab)
  if (row.tab || row.id?.startsWith("group:")) globalThis.dispatchEvent?.(new Event(MESSAGES_RESET))
  if (loc.hash === row.href) globalThis.dispatchEvent?.(new HashChangeEvent("hashchange"))
  else loc.hash = row.href
}

/**
 * -> { holdFor(tab), menu }: spread holdFor(tab) on that tab's link, render `menu` once. `route` is the tab lit,
 * `directUnread` whether a one-to-one message is unread (the Messages tab's own dot).
 */
export function useDockMenus(ctx, { route, directUnread }) {
  // Which menu is open lives in DockMenuHost, so opening and closing one redraws the menu only, not the bar.
  const setOpen = useRef(null)
  const handlers = useRef(null)
  // The finger's x at touch-down and while it slides, so the menu that opens knows where the thumb is.
  const thumbX = useRef(null)
  const set = f => setOpen.current?.(f)
  handlers.current ??= Object.fromEntries(DOCK_MENU_TABS.map(t => [t, withThumbX(holdHandlers(() => set(t), { onDismiss: () => set(o => (o === t ? null : o)) }), thumbX)]))
  useEffect(() => () => Object.values(handlers.current).forEach(h => h.onPointerCancel()), [])
  const holdFor = t => handlers.current[t] ?? {}
  const menu = <DockMenuHost bind={setOpen} ctx={ctx} route={route} directUnread={directUnread} thumbX={thumbX} />
  return { holdFor, menu }
}

/** Records the pointer's x into `into` before the hold's own handlers run (the hold opens from inside them). */
export function withThumbX(h, into) {
  const note = (name) => e => { if (Number.isFinite(e?.clientX)) into.current = e.clientX; return h[name](e) }
  return { ...h, onPointerDown: note("onPointerDown"), onPointerMove: note("onPointerMove"), onContextMenu: note("onContextMenu") }
}

function DockMenuHost({ bind, ctx, route, directUnread, thumbX }) {
  const [open, setOpen] = useState(null)
  bind.current = setOpen
  const list = open && <DockMenu tab={open} ctx={ctx} route={route} directUnread={directUnread} thumbX={THUMB_TABS.has(open) ? thumbX.current : null} onClose={() => setOpen(null)} />
  // On <body>, as the avatar's: the bar's backdrop-filter would make it the containing block and clip it.
  return list && globalThis.document?.body ? createPortal(list, document.body) : list
}

/** Read when the hold lands, not watched by the bar: the bar would redraw on every change otherwise (as the phone). */
function rowsNow(tab, ctx, route, directUnread, g) {
  const me = ctx.session?.pubkey
  if (tab === "feed") {
    const feeds = visibleFeeds(feedList(READERS), loadMenu())
    return dockRows("feed", { feeds, feedNow: loadChoice(globalThis.localStorage, feedList(READERS)).mode })
  }
  if (tab === "messages") {
    const unread = loudGroups(unreadGroups(g), groupMutes(g.me)) // a muted group's row never wears the red dot
    const groups = (g.entries ?? []).map(e => ({ ref: e.ref, name: g.groups?.get(groupKey(e.ref))?.info?.name ?? e.name ?? e.ref.id, unread: unread.has(groupKey(e.ref)) }))
    return dockRows("messages", { showing: route === "messages" ? savedMessagesTab() : null, directUnread, groups, maxRows: menuRows(roomAbove("messages")) })
  }
  if (tab === "wot") return dockRows("wot", { layers: offeredLayers(makeOuter(rankCopyFor(me), false)), layerNow: wotLayerToOpen(route) })
  return dockRows("vault", { vaultNow: vaultNow(globalThis.location?.hash, keptVault(me)?.mode), vaultNews: getVaultUnread() > 0 })
}

function DockMenu({ tab, ctx, route, directUnread, thumbX, onClose }) {
  const ref = useRef()
  const thumb = Number.isFinite(thumbX)
  // Thumb-centred: measured and placed before the first paint, so it never shows a frame at an edge. Set on the
  // element, not through `style`, so a redraw (a group landing) leaves it where it opened.
  useLayoutEffect(() => {
    const el = ref.current
    if (!thumb || !el) return
    const vw = document.documentElement?.clientWidth || globalThis.innerWidth
    // offsetWidth, not getBoundingClientRect: the open animation scales it, which would shift it off the finger.
    el.style.left = `${Math.round(thumbLeft(thumbX, el.offsetWidth, vw))}px`
  }, [])
  // Groups and their dots stay live while the menu is up (a group's name or a message may land meanwhile).
  const [, tick] = useState(0)
  useEffect(() => onGroups(() => tick(n => n + 1)), [])
  const g = getGroups()
  const rows = rowsNow(tab, ctx, route, directUnread, g)
  useEffect(() => {
    // Keyboard: the row nearest the tab first, as a finger finds it.
    const items = [...(ref.current?.querySelectorAll("[role=menuitem], [role=menuitemradio]") ?? [])]
    items.at(-1)?.focus({ preventScroll: true })
    const away = e => { if (!ref.current?.contains(e.target)) onClose() }
    const key = e => {
      if (e.key === "Escape") { e.preventDefault(); onClose() }
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        const all = [...(ref.current?.querySelectorAll("[role=menuitemradio], [role=menuitem]") ?? [])]
        const at = all.indexOf(document.activeElement)
        all[(at + (e.key === "ArrowDown" ? 1 : all.length - 1)) % all.length]?.focus()
        e.preventDefault()
      }
    }
    // Next tick: the pointerdown that opened it must not close it.
    const t = setTimeout(() => addEventListener("pointerdown", away), 0)
    addEventListener("keydown", key, true)
    return () => { clearTimeout(t); removeEventListener("pointerdown", away); removeEventListener("keydown", key, true) }
  }, [])
  const side = thumb ? undefined : sideOf(tab)
  const pick = row => { onClose(); goTo(row) }
  // Drawn top to bottom, so the last row is on top and the first sits over the finger.
  return (
    <div class={`account-switch above dock-menu dock-menu-${tab}`} style={side} role="menu" aria-label={MENU_LABEL[tab]} ref={ref}>
      {[...rows].reverse().map(row => [
        <button key={row.id} type="button" role={row.id === "search" ? "menuitem" : "menuitemradio"} aria-checked={row.id === "search" ? undefined : !!row.current}
          class={row.current ? "dock-menu-row on" : "dock-menu-row"} onClick={() => pick(row)}>
          <span class="account-switch-icon">{row.wot ? <WotIcon name={row.wot} size={18} /> : <RowIcon d={row.icon} />}</span>
          <span class="account-switch-name dock-menu-name">{row.title}</span>
          {row.unread && <><span class="dock-menu-dot" aria-hidden="true" /><span class="sr-only">, unread</span></>}
          {row.current && <svg class="account-switch-check" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>}
        </button>,
        row.dividerBelow && <div key={`${row.id}-line`} class="account-switch-divider" aria-hidden="true" />,
      ])}
    </div>
  )
}

const MENU_LABEL = { feed: "Feeds", messages: "Messages", wot: "Web of Trust", vault: "Vault pages" }

const RowIcon = ({ d }) => (
  <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={d} /></svg>
)

/** Lines the menu up with its tab's outer edge: the left edge for Feed, the right for Vault (and Messages / WoT if no x). */
function sideOf(tab, doc = globalThis.document, win = globalThis) {
  const r = doc?.querySelector?.(`.tabbar [data-dock-tab="${tab}"]`)?.getBoundingClientRect?.()
  if (!r) return undefined
  return RIGHT_SIDE.has(tab) ? { left: "auto", right: `${Math.max(12, Math.round(win.innerWidth - r.right))}px` } : { left: `${Math.max(12, Math.round(r.left))}px` }
}
