import { useEffect, useRef, useState } from "preact/hooks"
import { actionContext, addressOf } from "../net/actions.js"
import { formatSats } from "../net/notifications.js"
import { ensureWallet, mayBePaid, onWallet, walletState, zapDefault } from "../net/wallet.js"
import { beginPending, endPending, isZapPending, pendingKey, waitForReceipt } from "../net/zap-receipt-watch.js"
import { canZap, onZapButton, zapButtonOn } from "../net/post-buttons.js"
import { MAX_ZAP_SATS, PRESET_SATS, ZAP_COMMENT_MAX, onZapTotals, wantTotals, lightningOf, zap, zapComment, zapTotal } from "../net/zaps.js"
import { ZappersList } from "./ZappersList.jsx"
import { useProfile } from "./useProfile.js"
import { showToast } from "./Toast.jsx"
import { walletErrorText } from "../screens/wallet-read-text.js"

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) import("../styles/wallet.css")

const BOLT = "M13 2 4.5 13.5H11L10 22l8.5-11.5H12z"
const HOLD_MS = 500

/** A zap's pill (ZapNotificationBanner ZapPill): "Zapping Name" with the sats while it goes, "Zapped Name" for 3 s once
 *  paid, "Zap failed" for 5 s, and "Sent to Name, may still pay" when the wallet didn't answer clearly. That last one
 *  ends: "Zapped" when the receipt turns up, or "missed" when the receipt window closes without it ("Zeus never got
 *  this zap", fit doc M4). `name` is the profile's name, else the first 8 of the pubkey (ZapService). `app`: the
 *  wallet app (net/wallet.js walletApp); `minibits`: the older flag, for a zap begun before the tag. */
export function zapFeedback(status, name, sats, { minibits = false, app } = {}) {
  const amount = `${Number(sats).toLocaleString("en-US")} sats`
  const label = status === "sending" ? `Zapping ${name}` : status === "sent" ? `Zapped ${name}` : status === "pending" ? `Sent to ${name}, may still pay`
    : status === "missed" ? missedText(app ?? minibits, true) : "Zap failed"
  return {
    message: `${label} · ${amount}`, label: `${label}, ${amount}`, icon: status === "failed" || status === "missed" ? "warn" : "bolt",
    tone: status === "sending" || status === "pending" ? "accent" : status === "sent" ? "success" : "error",
    seconds: status === "sending" ? 0 : status === "sent" ? 3 : status === "missed" ? 8 : 5,
  }
}

/** What a zap that never got a receipt comes to. Zeus and Minibits only pay a request they got while running, and a
 *  request they missed is gone (ephemeral; Zeus also drops a pay older than 10 minutes), so for them it is said
 *  plainly; another wallet may just not publish receipts. `app`: "zeus", "minibits" or "other" (net/wallet.js
 *  walletApp); `true` reads as Minibits, `false` as another wallet. */
export function missedText(app, short = false) {
  const name = app === "zeus" ? "Zeus" : app === true || app === "minibits" ? "Minibits" : null
  if (name) return short ? `${name} never got this zap` : `${name} never got this zap. Open ${name} and zap again.`
  return short ? "No receipt for this zap" : "No receipt for this zap. Check your wallet before you zap again."
}

/** A zap the wallet didn't answer in time, or answered with an error that doesn't rule it out, may still be paid: never
 *  "failed", which invites a second zap of the same amount (Tron S1 on #3550, kept when the built-in wallet went). */
export const zapMayStillPay = mayBePaid

/** A second zap to something whose last zap may still pay, that the user chose not to send. Nothing was asked. */
export class ZapHeld extends Error {}
let zapsShown = 0

/** zap(), with its pill from "Zapping" to "Zapped" or "Zap failed". Each zap keeps its own pill, as two zaps in a row
 *  each get theirs on the iPhone. Throws what zap() threw; a zap that may still pay carries `settled`, a promise of
 *  whether its receipt turned up (net/zap-receipt-watch.js). While one waits, a second zap to the same thing asks
 *  first (ZapPendingGuard) and throws ZapHeld when the answer is no. `pay`, `watch`, `ask` are for tests. */
export async function zapWithFeedback(ctx, { recipient, note, sats, name, comment = "", item = null }, pay = zap,
  { watch = waitForReceipt, ask = q => globalThis.confirm?.(q) ?? true } = {}) {
  const key = `zap:${++zapsShown}`, who = name || recipient.slice(0, 8)
  // An article (any addressable note) is zapped by its address too, so clients counting by address see it.
  const address = note ? addressOf(note) ?? undefined : undefined
  const held = pendingKey({ noteId: note?.id ?? item?.commentId, address, recipient })
  if (isZapPending(held) && !ask("Your last zap here may still pay. Zap again anyway?")) throw new ZapHeld("Not sent: your last zap here may still pay.")
  showToast({ key, ...zapFeedback("sending", who, sats) })
  try {
    await pay(ctx, { recipient, note, sats, ...(comment ? { comment } : {}), ...(address ? { address } : {}), ...(item ? { item } : {}) })
    showToast({ key, ...zapFeedback("sent", who, sats) })
  } catch (e) {
    const pending = zapMayStillPay(e)
    showToast({ key, ...zapFeedback(pending ? "pending" : "failed", who, sats) })
    if (pending && e.zap) {
      beginPending(held)
      e.settled = Promise.resolve().then(() => watch(e.zap)).catch(() => false).then(found => {
        endPending(held)
        if (found) e.zap.found?.()
        showToast({ key, ...zapFeedback(found ? "sent" : "missed", who, sats, { minibits: e.zap.minibits, app: e.zap.app }) })
        return found
      })
    }
    throw e
  }
}

/** The signed-in account's wallet, read on first use and re-rendering when it changes. */
export function useWallet() {
  const pubkey = actionContext()?.session.pubkey
  const [w, setW] = useState(walletState)
  useEffect(() => { const off = onWallet(setW); ensureWallet(pubkey); setW(walletState()); return off }, [pubkey])
  return w
}

/** Wallet & Zaps › "Zap buttons on posts", re-rendering when it is switched (net/post-buttons.js). */
export function useZapButtonOn() {
  const [on, setOn] = useState(zapButtonOn)
  useEffect(() => { setOn(zapButtonOn()); return onZapButton(setOn) }, [])
  return on
}

/**
 * The zap button, as on the iPhone (FeedNoteRow+NoteBody, PersonProfileView.zapPill): a tap zaps the default
 * amount, a long press (or right-click) picks one. With no wallet a note still shows the sats others sent, and a
 * profile shows nothing. `note` zaps that note's author for it; `pubkey` alone zaps the person. `pickFirst`: a tap opens
 * the amounts with your default filled in, as the iPhone's article reader does (ArticleReaderView zapSheetContext).
 */
/** `item`: what an Audio zap is about (Audio plan B8, readers/audio-zap-item.js audioZapItem). */
export function ZapButton({ note, pubkey, pickFirst = false, item = null }) {
  const ctx = actionContext()
  const wallet = useWallet()
  const on = useZapButtonOn()
  const id = note?.id
  const recipient = note?.pubkey ?? pubkey
  const [total, setTotal] = useState(() => id ? zapTotal(id) : null)
  const [state, setState] = useState(null) // null | "busy" | "sent" | { error }
  const [picking, setPicking] = useState(false)
  const [listing, setListing] = useState(false) // who zapped (ZappersListView)
  const hold = useRef(null), held = useRef(false)
  // No lightning address on a loaded profile: the bolt dims and a tap says why, as on the iPhone, rather than failing.
  const profile = useProfile(recipient)
  const noLightning = !!profile && !lightningOf(profile)

  useEffect(() => {
    if (!id) return
    setTotal(zapTotal(id))
    const off = onZapTotals(z => { if (z === id) setTotal(zapTotal(id)) })
    if (ctx) wantTotals(ctx, id)
    return off
  }, [id, !!ctx])

  if (!ctx) return null
  const sats = total?.sats ?? 0
  const trusted = pk => pk === ctx.session.pubkey || ctx.account?.follows?.includes(pk)
  const list = listing && <ZappersList ctx={ctx} noteId={id} trusted={trusted} onClose={() => setListing(false)}
    onPerson={pk => { setListing(false); location.hash = `#/profile/${pk}` }} />
  // No wallet, zap buttons switched off, or a read-only sign-in (it can't sign the zap request): no bolt to tap
  // (plan §2d canZap, the same answer for notes, articles, audio and profiles).
  if (!canZap({ wallet, readOnly: ctx.signer?.readOnly, on })) {
    if (!sats) return null
    // Nothing to zap from, but the sats others sent still show, and who sent them.
    return (
      <span class="zap">
        <button type="button" class="note-action zap-total" aria-label={`${formatSats(sats)} sats zapped. Show who zapped`} aria-haspopup="dialog"
          aria-expanded={listing} onClick={e => { e.stopPropagation(); setListing(!listing) }}><Bolt filled />{formatSats(sats)}</button>
        {list}
      </span>
    )
  }

  const send = async (amount, comment = "") => {
    setPicking(false)
    setState("busy")
    try {
      await zapWithFeedback(ctx, { recipient, note, sats: amount, name: profile?.name, comment, ...(item ? { item } : {}) })
      setState("sent")
    } catch (e) {
      if (e instanceof ZapHeld) return setState(null)
      // May still pay: the pill says so, and the bolt doesn't invite a second zap as "didn't go through". Its receipt
      // decides: zapped, or the wallet never got it.
      if (!zapMayStillPay(e)) return setState({ error: walletErrorText(wallet.conn, e) })
      setState(e.settled ? "pending" : null)
      e.settled?.then(found => setState(found ? "sent" : { error: missedText(e.zap?.app ?? e.zap?.minibits) }))
    }
  }
  const pending = state === "pending"
  const busy = state === "busy", zapped = state === "sent" || total?.mine, error = state?.error
  const quick = zapDefault(wallet.defaultSats) // a tap never sends 0 sats
  const verb = note ? "Zap" : `Zap ${formatSats(quick)}`
  const name = error ? `Zap didn't go through: ${error}` : busy ? "Zapping…" : pending ? "Zap sent, may still pay" : zapped ? `Zapped${sats ? `, ${formatSats(sats)} sats` : ""}`
    : `${verb}${sats ? `, ${formatSats(sats)} sats zapped` : ""}${pickFirst ? ". Choose an amount" : ". Hold to choose an amount"}`

  // A hold opens the picker; the click that ends the hold must not also zap.
  const down = () => { held.current = false; hold.current = setTimeout(() => { held.current = true; setPicking(true) }, HOLD_MS) }
  const up = () => clearTimeout(hold.current)
  const click = () => {
    if (held.current) { held.current = false; return }
    if (noLightning) return setState({ error: "This profile has no lightning address, so it can't receive zaps" })
    if (!busy) pickFirst ? setPicking(true) : send(quick)
  }

  return (
    <span class="zap">
      <button type="button" class={`note-action zap-button${zapped ? " sent" : ""}${pending ? " pending" : ""}${error ? " failed" : ""}${!note ? " wide" : ""}${noLightning && !zapped ? " no-lightning" : ""}`}
        aria-label={name} title={name} aria-busy={busy || undefined} aria-haspopup="dialog" aria-expanded={picking}
        onPointerDown={noLightning ? undefined : down} onPointerUp={up} onPointerLeave={up} onClick={click}
        onContextMenu={e => { e.preventDefault(); e.stopPropagation(); up(); if (!busy) setPicking(true) }}>
        <Bolt filled={zapped} />
        {!note && verb}
      </button>
      {note && sats > 0 && <button type="button" class="note-action zap-count" aria-label={`${formatSats(sats)} sats zapped. Show who zapped`}
        aria-haspopup="dialog" aria-expanded={listing} onClick={e => { e.stopPropagation(); setPicking(false); setListing(!listing) }}>{formatSats(sats)}</button>}
      {error && <span class="zap-error" role="alert">{error}</span>}
      {picking && <AmountPicker initial={quick} onZap={send} onClose={() => setPicking(false)} />}
      {list}
    </span>
  )
}

/** The iPhone's custom zap amounts (CustomZapSheet): the presets, or any amount typed in, and an optional comment
 *  (empty unless the user writes one; a one-tap zap sends none). */
export function AmountPicker({ initial, onZap, onClose }) {
  const [amount, setAmount] = useState(String(initial))
  const [comment, setComment] = useState("")
  const n = Math.floor(Number(amount))
  const ok = Number.isFinite(n) && n >= 1 && n <= MAX_ZAP_SATS
  const box = useRef(null)
  useEffect(() => { box.current?.querySelector("input")?.focus() }, [])
  // Clicks inside stay here: the card under it opens its thread on a click.
  return (
    <div class="zap-picker" role="dialog" aria-label="Zap amount" ref={box} onClick={e => e.stopPropagation()}
      onKeyDown={e => { if (e.key === "Escape") onClose() }}>
      <div class="zap-presets">
        {PRESET_SATS.map(p => <button type="button" class={n === p ? "on" : ""} onClick={() => setAmount(String(p))}>{formatSats(p)}</button>)}
      </div>
      <label class="zap-custom"><span>Sats</span>
        <input type="number" inputmode="numeric" min="1" max={MAX_ZAP_SATS} value={amount} onInput={e => setAmount(e.currentTarget.value)}
          onKeyDown={e => { if (e.key === "Enter" && ok) onZap(n, zapComment(comment)) }} /></label>
      <input type="text" class="zap-comment" placeholder="Add a comment (optional)" aria-label="Zap comment, optional"
        maxLength={ZAP_COMMENT_MAX} value={comment} onInput={e => setComment(e.currentTarget.value)}
        onKeyDown={e => { if (e.key === "Enter" && ok) onZap(n, zapComment(comment)) }} />
      <div class="zap-picker-row">
        <button type="button" onClick={onClose}>Cancel</button>
        <button type="button" class="primary" disabled={!ok} onClick={() => onZap(n, zapComment(comment))}>{ok ? `Zap ${n.toLocaleString()} sats` : "Zap"}</button>
      </div>
    </div>
  )
}

const Bolt = ({ filled }) => (
  <svg viewBox="0 0 24 24" width="16" height="16" fill={filled ? "currentColor" : "none"} stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true">
    <path d={BOLT} />
  </svg>
)
