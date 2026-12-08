// The Relays feed's picker (RESEARCH/NV_RELAYS_FEED_PLAN_2026_12_08.md §2b): a sheet over the Feed, styled like Edit
// Feeds. "Your relays" lists the account's kind 10002 relays with their read / write marks; "Other relays" the ones pasted
// on this browser, with a box to paste another. Tick up to MAX_RELAYS; Done saves (net/relays-feed.js, this browser and
// account only) and the Feed reloads from just those. Cancel, Escape or a tap outside keeps the set as it was.
import { useEffect, useRef, useState } from "preact/hooks"
import { MAX_RELAYS, hostOf, loadRelaysFeed, relaysFeedUrl, saveRelaysFeed, yourRelays } from "../net/relays-feed.js"

if (import.meta.env) import("../styles/relay-picker.css")

const marks = r => (r.read && r.write ? "read and write" : r.read ? "read" : r.write ? "write" : "")

/** `account`: ctx.account. `me`: the signed-in pubkey. `onDone(selected)` after Done saved; `onClose` otherwise. */
export function RelayPicker({ account, me, onDone, onClose }) {
  const saved = loadRelaysFeed(me)
  const [selected, setSelected] = useState(saved.selected)
  const [extra, setExtra] = useState(saved.extra)
  const [draft, setDraft] = useState("")
  const [err, setErr] = useState("")
  const box = useRef(null)
  useEffect(() => { box.current?.querySelector(".relay-picker-done")?.focus() }, [])

  const mine = yourRelays(account)
  const others = extra.filter(u => !mine.some(r => r.url === u))
  // A picked relay no longer in the 10002 stays picked, under Other relays.
  for (const u of selected) if (!mine.some(r => r.url === u) && !others.includes(u)) others.push(u)
  const full = selected.length >= MAX_RELAYS

  const flip = url => {
    if (selected.includes(url)) return setSelected(selected.filter(u => u !== url))
    if (!full) setSelected([...selected, url])
  }
  const add = e => {
    e.preventDefault()
    const url = relaysFeedUrl(draft)
    if (!url) return setErr("That isn't a relay address. Paste one like wss://relay.example.com.")
    setErr(""); setDraft("")
    if (!mine.some(r => r.url === url) && !extra.includes(url)) setExtra([...extra, url])
    if (!selected.includes(url) && !full) setSelected([...selected, url])
  }
  const forget = url => { setExtra(extra.filter(u => u !== url)); setSelected(selected.filter(u => u !== url)) }
  const done = () => { saveRelaysFeed(me, { selected, extra: others }); onDone(loadRelaysFeed(me).selected) }

  const row = (url, sub, canForget) => {
    const on = selected.includes(url)
    const label = `${hostOf(url)}${sub ? `, ${sub}` : ""}`
    return (
      <li key={url} class={on ? "on" : ""}>
        <button type="button" class="relay-picker-row" role="checkbox" aria-checked={on} aria-disabled={!on && full} aria-label={label}
          title={!on && full ? `Up to ${MAX_RELAYS} relays` : url} onClick={() => flip(url)}>
          <span class="relay-picker-check" aria-hidden="true">{on ? "✓" : ""}</span>
          <span class="relay-picker-name"><span>{hostOf(url)}</span>{sub && <small>{sub}</small>}</span>
        </button>
        {canForget && <button type="button" class="relay-picker-forget" aria-label={`Forget ${hostOf(url)}`} title="Forget" onClick={() => forget(url)}>×</button>}
      </li>
    )
  }

  return (
    <div class="relay-picker-backdrop" onClick={onClose}>
      <div class="relay-picker" role="dialog" aria-modal="true" aria-labelledby="relay-picker-title" ref={box}
        onClick={e => e.stopPropagation()} onKeyDown={e => { if (e.key === "Escape") onClose() }}>
        <div class="relay-picker-head">
          <button type="button" class="relay-picker-cancel" onClick={onClose}>Cancel</button>
          <strong id="relay-picker-title">Relays</strong>
          <button type="button" class="relay-picker-done" disabled={!selected.length} onClick={done}>Done</button>
        </div>
        <div class="relay-picker-body">
          <p class="relay-picker-lead">The Relays feed shows notes from only these relays, and a post you start there goes only to them.</p>
          <h3>Your relays</h3>
          {mine.length ? <ul class="relay-picker-list">{mine.map(r => row(r.url, marks(r), false))}</ul>
            : <p class="relay-picker-none">Your relay list hasn't loaded. Paste a relay below.</p>}
          <h3>Other relays</h3>
          {others.length > 0 && <ul class="relay-picker-list">{others.map(u => row(u, "", extra.includes(u)))}</ul>}
          <form class="relay-picker-add" onSubmit={add} noValidate>
            <input type="url" inputmode="url" value={draft} onInput={e => { setDraft(e.currentTarget.value); setErr("") }}
              placeholder="wss://relay.example.com" aria-label="Relay address" aria-invalid={!!err} aria-describedby={err ? "relay-picker-err" : undefined}
              autocapitalize="off" autocorrect="off" spellcheck={false} enterkeyhint="done" />
            <button type="submit" class="small" disabled={!draft.trim()}>Add</button>
          </form>
          {err && <p id="relay-picker-err" class="relay-picker-err" role="alert">{err}</p>}
          <p class="relay-picker-foot" aria-live="polite">{selected.length} of {MAX_RELAYS} picked. Kept on this browser only.</p>
        </div>
      </div>
    </div>
  )
}
