// Switch Account (iPhone BottomTabBar accountSwitchButton): holding the avatar opens the list of this browser's
// accounts, and picking one switches to it (signer/accounts.js switchAccount reloads into it). A tap still does what it
// did. As on the phones (DockHoldMenu), a 120 ms hold or a 6 px slide opens it, and sliding onto a row and letting go
// picks that row. A right-click and the context-menu key also open it. Above the accounts are App settings, Mesh
// settings and Relay settings, as on the phones' profile menu (ProfileMenuSettings), so the menu opens with one account
// too (W-O11, Logen's yes to RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md question 2).
import { createPortal } from "preact/compat"
import { useEffect, useRef, useState } from "preact/hooks"
import { loadAccounts } from "../session.js"
import { switchAccount } from "../signer/accounts.js"
import { accountName, methodLabel } from "./account-label.js"
import { Avatar } from "./Avatar.jsx"
import { useProfile } from "./useProfile.js"
import { BOX } from "../box/mode.js"
import "../styles/account-switch.css"

/** The phones' hold: iOS DockHoldMenu.holdDelay (0.12 s), Android DockHoldMenu holdDelay (120 ms). */
export const HOLD_MS = 120
/** ...or this slide from where the press went down opens it at once (DockHoldMenu.slideOpen). */
export const SLIDE_OPEN_PX = 6
/** Let go this soon, unmoved and over no row, and it was a tap: the menu closes and the tap goes through. */
export const TAP_GRACE_MS = 300
/** Extra width either side of a row that still counts as on it (DockHoldMenu.rowSideSlop). */
export const ROW_SIDE_SLOP_PX = 28
const ROWS = ".account-switch [role=menuitemradio], .account-switch [role=menuitem]"

/** The settings rows, top to bottom (iPhone ProfileMenuSettings, plus Relay settings). Vault Mesh opens a box's
 *  devices page (#/devices), not Who Can Reach You (the inbox's trust rule); off a box there is none (menuSettings). */
export const MENU_SETTINGS = [
  { id: "app", title: "App settings", href: "#/settings", icon: "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z" },
  { id: "mesh", title: "Vault Mesh", href: "#/devices", icon: "M5 12a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM19 8a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM17 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM6.8 9.2l10.4-3.4M6.6 11.4l8.8 5.6" },
  { id: "relays", title: "Relay settings", href: "#/settings/relays", icon: "M5 7a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM19 7a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM12 21a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM6.5 6.5L17.5 6.5M6 7l5 10M18 7l-5 10" },
]

/** The rows this page shows: Vault Mesh only on a box, where it has a devices page. */
export const menuSettings = (box = BOX) => MENU_SETTINGS.filter(m => box || m.id !== "mesh")

/** The menu row under (x, y), with the side slop, or null. */
export function rowAt(x, y, doc = globalThis.document) {
  for (const row of doc?.querySelectorAll(ROWS) ?? []) {
    const r = row.getBoundingClientRect()
    if (x >= r.left - ROW_SIDE_SLOP_PX && x <= r.right + ROW_SIDE_SLOP_PX && y >= r.top - 1 && y <= r.bottom + 1) return row
  }
  return null
}

/**
 * The hold gesture as props for the avatar. `onHold` after HOLD_MS of a primary press or once it slides SLIDE_OPEN_PX,
 * or at once on a right-click or the context-menu key. The press keeps the pointer, so sliding marks the row under it
 * (class "held-over") and letting go on a row picks it (its click). Let go elsewhere after a slide: `onDismiss`. A
 * quick unmoved press is a tap: `onDismiss`, and its click goes through. A still hold let go on the avatar leaves the
 * menu up for a tap on a row, and its click doesn't follow the link. `timers`, `now` and `findRow` are for tests.
 */
export function holdHandlers(onHold, { onDismiss = () => {}, timers = globalThis, now = () => Date.now(), findRow = rowAt } = {}) {
  let timer = 0, from = null, downAt = 0, open = false, moved = false, visited = false, hovered = null, swallow = false
  const hover = row => {
    if (row === hovered) return
    hovered?.classList?.remove("held-over")
    row?.classList?.add("held-over")
    if (row) { visited = true; globalThis.navigator?.vibrate?.(5) }
    hovered = row
  }
  const fire = () => {
    timers.clearTimeout(timer)
    if (open) return
    open = true; swallow = true
    globalThis.navigator?.vibrate?.(10)
    onHold()
  }
  const end = () => { timers.clearTimeout(timer); from = null; hover(null) }
  return {
    onPointerDown: e => {
      if (e.button !== 0) return
      open = moved = visited = swallow = false
      from = [e.clientX, e.clientY]
      downAt = now()
      try { e.currentTarget?.setPointerCapture?.(e.pointerId) } catch { /* the pointer is already gone */ }
      timers.clearTimeout(timer)
      timer = timers.setTimeout(fire, HOLD_MS)
    },
    onPointerMove: e => {
      if (!from) return
      if (!moved && Math.hypot(e.clientX - from[0], e.clientY - from[1]) > SLIDE_OPEN_PX) { moved = true; fire() }
      if (open) hover(findRow(e.clientX, e.clientY))
    },
    onPointerUp: e => {
      if (!from) return
      const row = open ? findRow(e.clientX, e.clientY) : null
      const wasOpen = open, quick = now() - downAt < TAP_GRACE_MS
      end()
      if (!wasOpen) return
      if (row) return row.click()
      if (!moved && !visited && quick) { swallow = false; open = false; return onDismiss() }
      if (moved || visited) { open = false; onDismiss() }
    },
    onPointerCancel: end,
    onContextMenu: e => {
      e.preventDefault()
      if (from && open) return
      end(); open = false
      fire()
    },
    onClickCapture: e => { if (swallow) { e.preventDefault(); e.stopPropagation(); swallow = false } },
  }
}

/**
 * -> { holdProps, menu }: spread holdProps on the avatar's link or button, render menu next to it. `place` is the
 * menu's class: "above" (the phone's tab bar, opening upward) or "below".
 */
export function useAccountSwitch(ctx, { place = "above" } = {}) {
  const [open, setOpen] = useState(false)
  const handlers = useRef(null)
  handlers.current ??= holdHandlers(() => setOpen(true), { onDismiss: () => setOpen(false) })
  useEffect(() => () => handlers.current.onPointerCancel(), [])
  const holdProps = handlers.current
  const list = open && <AccountMenu ctx={ctx} place={place} onClose={() => setOpen(false)} />
  // Above the tab bar it goes on <body>: the bar's backdrop-filter makes it the containing block of anything fixed
  // inside it, and its overflow: hidden then clipped the menu out of sight while it still took the hold.
  const menu = list && place === "above" && globalThis.document?.body ? createPortal(list, document.body) : list
  return { holdProps, menu }
}

function AccountMenu({ ctx, place, onClose }) {
  const ref = useRef()
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState("")
  const accounts = loadAccounts()
  useEffect(() => {
    ref.current?.querySelector("[role=menuitem], [role=menuitemradio]")?.focus()
    const away = e => { if (!ref.current?.contains(e.target)) onClose() }
    const key = e => {
      if (e.key === "Escape") { e.preventDefault(); onClose() }
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        const items = [...(ref.current?.querySelectorAll("[role=menuitemradio], [role=menuitem]") ?? [])]
        const at = items.indexOf(document.activeElement)
        items[(at + (e.key === "ArrowDown" ? 1 : items.length - 1)) % items.length]?.focus()
        e.preventDefault()
      }
    }
    // Next tick: the pointerdown that opened it must not close it.
    const t = setTimeout(() => addEventListener("pointerdown", away), 0)
    addEventListener("keydown", key, true)
    return () => { clearTimeout(t); removeEventListener("pointerdown", away); removeEventListener("keydown", key, true) }
  }, [])
  const pick = async account => {
    if (account.pubkey === ctx.session.pubkey) return onClose()
    setBusy(account.pubkey); setErr("")
    try { await switchAccount({ account, vault: ctx.vault, signer: ctx.signer }) }
    catch (e) { setErr(String(e?.message ?? e)); setBusy("") }
  }
  return (
    <div class={`account-switch ${place}`} role="menu" aria-label="Switch Account" ref={ref}>
      {menuSettings().map(m => (
        <button key={m.id} type="button" role="menuitem" class="account-switch-setting" onClick={() => { onClose(); location.hash = m.href }}>
          <span class="account-switch-icon"><svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={m.icon} /></svg></span>
          <span class="account-switch-name">{m.title}</span>
        </button>
      ))}
      <div class="account-switch-divider" aria-hidden="true" />
      <div class="account-switch-title" aria-hidden="true">Switch Account</div>
      {accounts.map(a => <AccountItem key={a.pubkey} account={a} active={a.pubkey === ctx.session.pubkey} busy={busy === a.pubkey} disabled={!!busy} onPick={() => pick(a)} />)}
      {err && <p class="account-switch-error" role="alert">{err}</p>}
    </div>
  )
}

function AccountItem({ account, active, busy, disabled, onPick }) {
  const p = useProfile(account.pubkey)
  return (
    <button type="button" role="menuitemradio" aria-checked={active} disabled={disabled && !busy} aria-busy={busy || undefined} onClick={onPick}>
      <Avatar pubkey={account.pubkey} size={28} />
      <span class="account-switch-names">
        <span class="account-switch-name">{accountName(account, p)}</span>
        <span class="account-switch-kind">{busy ? "Switching…" : methodLabel(account)}</span>
      </span>
      {active && <svg class="account-switch-check" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>}
    </button>
  )
}
