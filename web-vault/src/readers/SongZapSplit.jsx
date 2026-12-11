// Zap a song that names its payees (NIP-57 `zap` tags; Android SongZapSplitPill #3224, iOS twin): the pill opens who
// gets what (sats and share each), an amount, and a Zap button that pays every payee their part, each zap naming the
// song (["a", address]). A payee with no lightning address is listed and left out, their share going to the rest. On
// song rows and in Now Playing. Like a note's Zap, it needs a wallet and a signer.
import { useEffect, useRef, useState } from "preact/hooks"
import { NoZapNote } from "./AudioZap.jsx"
import { audioZapItem } from "./audio-zap-item.js"
import { trackTarget } from "./audio-comments.js"
import { percentLabel, splitShares } from "./zap-splits.js"
import { useWallet, zapWithFeedback } from "../components/ZapButton.jsx"
import { actionContext } from "../net/actions.js"
import { fetchProfiles, getProfile, onProfiles } from "../net/profiles.js"
import { lightningOf } from "../net/zaps.js"
import { formatSats } from "../net/notifications.js"
import { zapDefault } from "../net/wallet.js"
import { MAX_ZAP_SATS } from "../net/zaps.js"

const nameOf = pk => getProfile(pk)?.name || `${pk.slice(0, 8)}…`

/** The payees' profiles: { asked, has(pk), takes(pk) }, re-rendering as they land. Asked once on your read relays,
 *  then on the relay each zap tag names for whoever is still missing. */
function usePayees(splits) {
  const [, bump] = useState(0)
  const [asked, setAsked] = useState(false)
  const key = splits.map(s => s.pubkey).join(",")
  useEffect(() => onProfiles(() => bump(n => n + 1)), [])
  useEffect(() => {
    const ctx = actionContext()
    if (!ctx || !splits.length) return
    let live = true
    setAsked(false)
    const pks = splits.map(s => s.pubkey)
    fetchProfiles(ctx.vault, pks, ctx.account.relays.read, { save: false }).catch(() => {})
      .then(() => Promise.all(splits.filter(s => !getProfile(s.pubkey) && s.relay)
        .map(s => fetchProfiles(ctx.vault, [s.pubkey], [s.relay], { save: false, force: true }).catch(() => {}))))
      .then(() => live && setAsked(true))
    return () => { live = false }
  }, [key])
  return { asked, has: pk => !!getProfile(pk), takes: pk => !!lightningOf(getProfile(pk)) }
}

export function SongZapSplit({ splits, address, artist }) {
  const wallet = useWallet()
  const payees = usePayees(splits)
  const [open, setOpen] = useState(false)
  const [amount, setAmount] = useState("")
  const [state, setState] = useState(null) // null | "busy" | { sent, of, failed: [name] }
  const box = useRef(null)
  useEffect(() => {
    if (!open) return
    const away = e => { if (!box.current?.contains(e.target)) setOpen(false) }
    const esc = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [open])
  const ctx = actionContext()
  const payable = splits.filter(s => payees.takes(s.pubkey))
  if (!payable.length) return payees.asked ? <NoZapNote name={artist} /> : null
  if (!ctx || ctx.signer?.readOnly || wallet.status !== "ready") return null
  const quick = zapDefault(wallet.defaultSats)
  const n = amount === "" ? quick : Math.floor(Number(amount))
  const ok = Number.isFinite(n) && n >= 1 && n <= MAX_ZAP_SATS
  const shares = ok ? splitShares(payable, n) : []
  const left = splits.filter(s => !payable.includes(s))
  const item = audioZapItem(trackTarget(address))
  const send = async () => {
    const parts = shares.filter(s => s.sats > 0)
    setState("busy")
    const failed = []
    // One after another: each is its own zap request and invoice, and the wallet pays one at a time.
    for (const s of parts) {
      try { await zapWithFeedback(ctx, { recipient: s.pubkey, sats: s.sats, name: nameOf(s.pubkey), item }) } catch { failed.push(nameOf(s.pubkey)) }
    }
    setState({ sent: parts.length - failed.length, of: parts.length, failed })
  }
  const busy = state === "busy"
  return (
    <span class="song-split note-actions audio-zap" ref={box} onClick={e => e.stopPropagation()}>
      <button type="button" class="note-action zap-button wide song-split-pill" aria-haspopup="dialog" aria-expanded={open}
        aria-label={`Zap ${artist || "the artist"} ${formatSats(quick)} sats, split ${splits.length} ways`} onClick={() => setOpen(o => !o)}>
        <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M13 2L4 14h7l-1 8 9-12h-7z" /></svg>
        Zap {formatSats(quick)}
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M16 3h5v5M8 3H3v5M21 3l-9 9v9M3 3l6 6" /></svg>
      </button>
      {open && (
        <div class="song-split-sheet" role="dialog" aria-label={`Split between ${splits.length}`}>
          <strong>Split between {splits.length}</strong>
          <ul class="song-split-list">
            {shares.map(s => <li key={s.pubkey}><span>{nameOf(s.pubkey)}</span><span class="muted">{formatSats(s.sats)} {s.sats === 1 ? "sat" : "sats"} ({percentLabel(s.percent)})</span></li>)}
            {left.map(s => <li key={s.pubkey} class="muted"><span>{nameOf(s.pubkey)}</span><span>{payees.has(s.pubkey) || payees.asked ? "can't take zaps, left out" : "looking up…"}</span></li>)}
          </ul>
          {shares.some(s => s.sats === 0) && <p class="muted small">A part under 1 sat is skipped.</p>}
          <label class="zap-custom"><span>Sats</span>
            <input type="number" inputmode="numeric" min="1" max={MAX_ZAP_SATS} value={amount === "" ? String(quick) : amount} onInput={e => setAmount(e.currentTarget.value)} /></label>
          {state && state !== "busy" && <p class="small" role="status">{state.failed.length ? `Sent ${state.sent} of ${state.of}. Didn't go through: ${state.failed.join(", ")}` : `Sent to all ${state.of}`}</p>}
          <div class="zap-picker-row">
            <button type="button" onClick={() => setOpen(false)}>Close</button>
            <button type="button" class="primary" disabled={!ok || busy} aria-busy={busy || undefined} onClick={send}>{busy ? "Zapping…" : ok ? `Zap ${n.toLocaleString()} ${n === 1 ? "sat" : "sats"}` : "Zap"}</button>
          </div>
        </div>
      )}
    </span>
  )
}
