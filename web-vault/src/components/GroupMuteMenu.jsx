// A group's Notifications picker (per-group mute, Logen 12-07; net/group-mute.js): On / Mentions only / Mute for
// 1 hour / 8 hours / until turned back on. Two looks: `row`, a bell button on the group's row in the Groups list (a
// right-click on the row opens it too), and `info`, the "Notifications" line in the group's info above Leave. The
// list has the Feed picker's look (feed-mode-list in feeds.css). Kept in this browser only.
import { useEffect, useRef, useState } from "preact/hooks"
import { Icon, useDismiss } from "./FeedPickerMenu.jsx"
import { MUTE_CHOICES, choiceOf, groupMute, muteLabel, onGroupMute, setGroupMute } from "../net/group-mute.js"

export const BELL = "M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9M10.3 21a1.94 1.94 0 0 0 3.4 0"
export const BELL_OFF = "M8.7 3A6 6 0 0 1 18 8a21.3 21.3 0 0 0 .6 5M17 17H3s3-2 3-9a4.67 4.67 0 0 1 .3-1.7M10.3 21a1.94 1.94 0 0 0 3.4 0M2 2l20 20"
export const AT = "M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0zM16 8v5a3 3 0 0 0 6 0v-1a10 10 0 1 0-3.92 7.94"
export const muteIcon = m => (m.mode === "muted" ? BELL_OFF : m.mode === "mentions" ? AT : BELL)

/** A group's setting now, redrawn when any group's mute changes and when a timed one runs out. */
export function useGroupMute(me, key) {
  const [, tick] = useState(0)
  useEffect(() => onGroupMute(() => tick(n => n + 1)), [])
  const m = groupMute(me, key)
  useEffect(() => {
    if (!m.until) return
    // Once a minute, so "Muted for 23 min" counts down, and once more just after it runs out.
    const t = setTimeout(() => tick(n => n + 1), Math.min(60_000, Math.max(0, m.until * 1000 - Date.now()) + 500))
    return () => clearTimeout(t)
  })
  return m
}

/** `open`/`setOpen` from the caller lets the row's right-click open the same list. */
export function GroupMuteMenu({ me, groupKey: key, name, variant = "row", open: openIn, setOpen: setOpenIn }) {
  const [own, setOwn] = useState(false)
  const open = openIn ?? own, setOpen = setOpenIn ?? setOwn
  const ref = useRef(null)
  useDismiss(open, setOpen, ref)
  const m = useGroupMute(me, key)
  const current = choiceOf(m), label = muteLabel(m)
  const pick = id => { setOpen(false); setGroupMute(me, key, id) }
  return (
    <div class={`feed-mode-menu group-mute group-mute-${variant}`} ref={ref}>
      {variant === "info"
        ? <button type="button" class="group-mute-line" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(!open)}>
          <Icon d={muteIcon(m)} size={18} /><span class="group-mute-title">Notifications</span><span class="muted small">{label}</span>
        </button>
        : <button type="button" class={`group-mute-btn${m.mode !== "on" ? " set" : ""}`} aria-haspopup="menu" aria-expanded={open}
          aria-label={`Notifications for ${name}: ${label}`} title={`Notifications: ${label}`} onClick={() => setOpen(!open)}>
          <Icon d={muteIcon(m)} size={16} />
        </button>}
      {open && <div class="feed-mode-list group-mute-list" role="menu" aria-label={`Notifications for ${name}`}>
        {MUTE_CHOICES.map(c => {
          // A timed mute ticks 1 hour while at most an hour is left, else 8 hours (Android GroupMuteRule.isChoice).
          const on = c.id === current
          return (
            <button key={c.id} type="button" role="menuitemradio" aria-checked={on} class={on ? "on" : ""} onClick={() => pick(c.id)}>
              <span>{c.label}</span><span class="check" aria-hidden="true">{on ? "✓" : ""}</span>
            </button>
          )
        })}
        {m.until && <p class="group-mute-note muted small">{label}</p>}
      </div>}
    </div>
  )
}
