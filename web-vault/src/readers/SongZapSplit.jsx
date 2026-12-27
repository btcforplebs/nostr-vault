// Zap a song that names its payees (NIP-57 `zap` tags; Android SongZapSplitPill #3224, iOS twin): the pill opens who
// gets what (sats and share each), an amount, and a Zap button that pays every payee their part, each zap naming the
// song (["a", address]). A payee with no lightning address is listed and left out, their share going to the rest. On
// song rows and in Now Playing. When some of it fails, Zap pays only who is left (song-split-round.js). Like a note's Zap, it needs a wallet and a signer.
import { useEffect, useRef, useState } from "preact/hooks"
import { NoZapNote } from "./AudioZap.jsx"
import { audioZapItem } from "./audio-zap-item.js"
import { trackTarget } from "./audio-comments.js"
import { percentLabel, splitShares } from "./zap-splits.js"
import { useWallet, zapWithFeedback } from "../components/ZapButton.jsx"
import { actionContext } from "../net/actions.js"
import { fetchProfiles, getProfile, onProfiles } from "../net/profiles.js"
import { lightningOf, zap } from "../net/zaps.js"
import { formatSats } from "../net/notifications.js"
import { walletState, zapDefault } from "../net/wallet.js"
import { MAX_ZAP_SATS } from "../net/zaps.js"
import { clearRound, leftIn, onRounds, payRound, roundKey, roundOf } from "./song-split-round.js"

const PART_SAYS = { paid: "sent", paying: "zapping…", unclear: "may have been paid", unpaid: "not sent" }
const namesIn = (parts, state) => parts.filter(p => p.state === state).map(p => nameOf(p.pubkey)).join(", ")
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

/** `onOpen(bool)`: the sheet opened or closed. `title`: said in the sheet when its song isn't the one playing now. */
export function SongZapSplit({ splits, address, artist, title = "", onOpen }) {
  const wallet = useWallet()
  const payees = usePayees(splits)
  const [open, setOpen] = useState(false)
  const [amount, setAmount] = useState("")
  useEffect(() => { if (!open) return; onOpen?.(true); return () => onOpen?.(false) }, [open])
  const [, redraw] = useState(0)
  useEffect(() => onRounds(() => redraw(x => x + 1)), [])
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
  const without = splits.filter(s => !payable.includes(s))
  const item = audioZapItem(trackTarget(address))
  // The zap under way, or the last one: null before the first. While some of it is left, that is what Zap pays.
  const key = roundKey(ctx.session.pubkey, address), round = roundOf(key)
  const parts = round?.parts ?? [], left = leftIn(round), busy = !!round?.busy
  const leftSats = left.reduce((sum, p) => sum + p.sats, 0)
  // Everyone is paid by the wallet linked at the tap, though another is linked or it's disconnected before the last one.
  const send = () => payFrom(walletState())
  const payFrom = linked => payRound(key, shares, {
    // Each is its own zap request and invoice. Asked here already (`sure`), so the pending guard doesn't ask twice.
    pay: (p, { sure }) => zapWithFeedback(ctx, { recipient: p.pubkey, sats: p.sats, name: nameOf(p.pubkey), item }, (c, z) => zap(c, z, { wallet: linked }), sure ? { ask: () => true } : undefined),
    ask: p => globalThis.confirm?.(`${nameOf(p.pubkey)} may already have been paid ${formatSats(p.sats)} sats. Check your wallet first. Zap them again?`) ?? false,
    askUnsaved: () => globalThis.confirm?.("This browser can't save who has been paid, so if the page reloads, the next zap could pay the same people twice. Zap anyway?") ?? false,
  })
  // Anyone who may have been paid is named first: a new zap pays them too. A no keeps this one.
  const startNew = () => {
    const unsure = namesIn(parts, "unclear")
    if (unsure && !globalThis.confirm?.(`${unsure} may already have been paid. Check your wallet first. Start a new zap that pays everyone again?`)) return
    clearRound(key)
  }
  const toggle = () => { if (!open && !left.length) clearRound(key); setOpen(!open) } // a finished one isn't shown again
  return (
    <span class="song-split note-actions audio-zap" ref={box} onClick={e => e.stopPropagation()}>
      <button type="button" class="note-action zap-button wide song-split-pill" aria-haspopup="dialog" aria-expanded={open}
        aria-label={`Zap ${artist || "the artist"} ${formatSats(quick)} sats, split ${splits.length} ways`} onClick={toggle}>
        <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M13 2L4 14h7l-1 8 9-12h-7z" /></svg>
        Zap {formatSats(quick)}
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M16 3h5v5M8 3H3v5M21 3l-9 9v9M3 3l6 6" /></svg>
      </button>
      {open && (
        <div class="song-split-sheet" role="dialog" aria-label={`Split between ${splits.length}`}>
          <strong>Split between {splits.length}</strong>
          {title && <p class="muted small">For “{title}”, which isn't playing now.</p>}
          <ul class="song-split-list">
            {left.length > 0 ? parts.map(p => <li key={p.pubkey}><span>{nameOf(p.pubkey)}</span><span class="muted">{formatSats(p.sats)} {p.sats === 1 ? "sat" : "sats"} · {PART_SAYS[p.state]}</span></li>)
              : shares.map(s => <li key={s.pubkey}><span>{nameOf(s.pubkey)}</span><span class="muted">{formatSats(s.sats)} {s.sats === 1 ? "sat" : "sats"} ({percentLabel(s.percent)})</span></li>)}
            {!left.length && without.map(s => <li key={s.pubkey} class="muted"><span>{nameOf(s.pubkey)}</span><span>{payees.has(s.pubkey) || payees.asked ? "can't take zaps, left out" : "looking up…"}</span></li>)}
          </ul>
          {!left.length && shares.some(s => s.sats === 0) && <p class="muted small">A part under 1 sat is skipped.</p>}
          <label class="zap-custom"><span>Sats</span>
            <input type="number" inputmode="numeric" min="1" max={MAX_ZAP_SATS} disabled={busy || left.length > 0} value={amount === "" ? String(quick) : amount} onInput={e => setAmount(e.currentTarget.value)} /></label>
          {round && !busy && <p class="small" role="status">{!left.length ? `Sent to all ${parts.length}` : [`Sent ${parts.length - left.length} of ${parts.length}.`,
            namesIn(parts, "unpaid") && `Didn't go through: ${namesIn(parts, "unpaid")}.`,
            namesIn(parts, "unclear") && `May have been paid: ${namesIn(parts, "unclear")}. Check your wallet.`].filter(Boolean).join(" ")}</p>}
          {left.length > 0 && !busy && <button type="button" class="link small" onClick={startNew}>Start a new zap for everyone</button>}
          <div class="zap-picker-row">
            <button type="button" onClick={() => setOpen(false)}>Close</button>
            <button type="button" class="primary" disabled={busy || (!ok && !left.length)} aria-busy={busy || undefined} onClick={send}>{busy ? "Zapping…" : left.length ? `Zap the ${left.length} left, ${leftSats.toLocaleString()} ${leftSats === 1 ? "sat" : "sats"}` : ok ? `Zap ${n.toLocaleString()} ${n === 1 ? "sat" : "sats"}` : "Zap"}</button>
          </div>
        </div>
      )}
    </span>
  )
}
