// Wallet & Zaps: the one place for the wallet and zaps (plan W-W1, RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2).
// The Profile bolt, the desktop sidebar and Settings › "Wallet & Zaps" all open this page. Blocks in Logen's order:
// the built-in Cashu wallet where this page runs its own Haven (WalletCashu.jsx), the wallet (Nostr Wallet Connect), then Zaps: the zap-buttons switch, the
// default amount and which wallet pays. The link is a key to the wallet's money: once saved it is never shown again,
// only which relay it uses and the key the wallet knows this app by (net/wallet.js says how it is kept).
import { useEffect, useState } from "preact/hooks"
import { useAutoLook } from "../components/auto-look.js"
import { npubEncode } from "nostr-tools/nip19"
import { useWallet } from "../components/ZapButton.jsx"
import { WalletError, appKeyOf, canPay, choosePayer, connectWallet, disconnectWallet, getBalance, onPaid, parseWalletUri, setDefaultZap, zapDefault } from "../net/wallet.js"
import { MAX_ZAP_SATS } from "../net/zaps.js"
import { autoOnZapButtons } from "../net/post-buttons.js"
import { PostButtonsSwitch } from "../components/PostButtonsSwitch.jsx"
import { actionContext } from "../net/actions.js"
import { WalletReceive } from "./WalletReceive.jsx"
import { WalletHistory } from "./WalletHistory.jsx"
import { WalletSend } from "./WalletSend.jsx"
import { WalletBackup } from "./WalletBackup.jsx"
import { BuiltInWallet } from "./WalletCashu.jsx"
import { Spinner, Waiting } from "../components/Loading.jsx"

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) import("../styles/wallet.css")

/** Before a link is kept, ask the wallet for its balance (plan §2b): a typo'd or revoked link fails here, not on the
 *  first zap. A wallet that answers with an error (one that doesn't share its balance, say) still proves the link
 *  works. `balanceOf`: a fake in tests. Throws a message that never repeats the link. */
export async function testWalletUri(uri, balanceOf = getBalance) {
  const conn = parseWalletUri(uri)
  try { await balanceOf(conn) } catch (e) {
    if (e instanceof WalletError) return
    throw new Error(`Couldn't reach that wallet: ${String(e?.message ?? e)} Check the link and try again.`)
  }
}

export function WalletScreen() {
  const wallet = useWallet()
  // The first wallet turns zap buttons on, once (plan §2b); after that the switch below is the user's.
  useEffect(() => { if (canPay(wallet)) autoOnZapButtons() }, [wallet.payer])
  return (
    <main class="screen wallet">
      <header class="screen-head"><h2>Wallet</h2></header>
      <BuiltInWallet />
      {wallet.status === "loading" ? <Waiting>Opening your wallet…</Waiting>
        // The iPhone's order (WalletLightningTab): the balance first, then the lightning address (it heads Receive), Receive,
        // Send and History; which wallet is linked, and Disconnect, come after.
        : wallet.status === "ready" ? <><Connected wallet={wallet} /><WalletReceive wallet={wallet} pubkey={actionContext()?.session.pubkey} /><WalletSend wallet={wallet} /><WalletHistory wallet={wallet} /><Linked wallet={wallet} /></> : <Connect />}
      {/* The wallet saved on the user's Nostr account (WalletBackup.jsx): save this one there, or use the one saved. */}
      {wallet.status !== "loading" && <WalletBackup wallet={wallet} />}
      {wallet.status !== "loading" && <ZapsCard wallet={wallet} />}
    </main>
  )
}

function Connect() {
  // Nothing linked yet: say so, and show the form only when asked (WalletLightningTab nwcNotConfiguredCard).
  const [open, setOpen] = useState(false)
  const [uri, setUri] = useState("")
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState(false)
  const save = async e => {
    e.preventDefault()
    setBusy(true); setErr("")
    try { await testWalletUri(uri); await connectWallet(uri); setUri("") } catch (x) { setErr(String(x?.message ?? x)) } finally { setBusy(false) }
  }
  if (!open) return (
    <section class="card wallet-card wallet-empty">
      <svg class="wallet-empty-icon" viewBox="0 0 24 24" width="32" height="32" aria-hidden="true"><path d="M13 2L4 14h7l-1 8 9-12h-7z" fill="currentColor" /><path d="M3 3l18 18" stroke="currentColor" stroke-width="2" stroke-linecap="round" /></svg>
      <h3>No Wallet Connected</h3>
      <p class="muted small">Link a wallet you already use to send and receive zaps.</p>
      <button type="button" class="primary" onClick={() => setOpen(true)}>Connect a wallet</button>
    </section>
  )
  return (
    <form class="card wallet-card" onSubmit={save}>
      <h3>Wallet Connect</h3>
      <p class="muted small">Paste a nostr+walletconnect:// link from your wallet (Alby Hub, Coinos, Primal, Zeus and others make one).</p>
      {/* A password field: the link spends money, so it isn't shown on screen or kept by the browser's autofill. */}
      <input class="wallet-uri" type="password" autofocus autocomplete="off" autocapitalize="off" spellcheck={false}
        placeholder="nostr+walletconnect://…" value={uri} onInput={e => setUri(e.currentTarget.value)} aria-label="Wallet connection link" />
      {err && <p class="error" role="alert">{err}</p>}
      <button class="primary" disabled={busy || !uri.trim()} aria-busy={busy || undefined}>{busy ? "Checking the wallet…" : "Connect wallet"}</button>
      <p class="muted small">The link stays in this browser and is deleted when you sign out. Its encryption only keeps it out of plain sight on this device: script on this page, or anyone who copies this browser's profile, can still read it. Anyone with the link can spend from the wallet, so give this app a connection with a spending limit.</p>
    </form>
  )
}

/** The balance as the hero (WalletLightningTab balanceCard): "LIGHTNING BALANCE", the sats large, a spinner while it
 *  reads and "--" when it can't. Exported for the test that it re-reads the balance after a payment (`balanceOf`: a fake
 *  there). */
export function Connected({ wallet, balanceOf = getBalance }) {
  const [balance, setBalance] = useState(null) // msat
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState(false)
  const refresh = async () => {
    setBusy(true); setErr("")
    try { setBalance(await balanceOf(wallet.conn)) } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }
  useEffect(() => { setBalance(null); refresh() }, [wallet.conn])
  useEffect(() => onPaid(refresh), [wallet.conn])
  // No Refresh button (Logen 2026-11-04): the balance is read again on its own, quietly (no spinner over the number).
  useAutoLook(async () => { if (!busy) setBalance(await balanceOf(wallet.conn)) }, { every: 60_000 }, [wallet.conn])
  return (
    <section class="card wallet-card wallet-hero" aria-label="Lightning balance">
      <div class="wallet-hero-head">
        <span class="wallet-bolt" aria-hidden="true">⚡</span><span class="wallet-hero-label">LIGHTNING BALANCE</span>
        {busy && <Spinner label="Reading the balance" />}
      </div>
      {err ? <p class="error" role="alert">{err}</p>
        : balance !== null ? <p class="wallet-balance"><span class="wallet-sats-big">{Math.floor(balance / 1000).toLocaleString()}</span> <span class="muted">sats</span></p>
        : !busy && <p class="wallet-balance"><span class="wallet-sats-big muted">--</span></p>}
    </section>
  )
}

/** Which wallet is linked (its relay and the key it knows this app by), and Disconnect. */
function Linked({ wallet }) {
  const [confirm, setConfirm] = useState(false)
  const host = (() => { try { return new URL(wallet.conn.relay).host } catch { return wallet.conn.relay } })()
  return (
    <section class="card wallet-card">
      <h3>Wallet Connect</h3>
      <div class="wallet-row"><span>Relay</span><span class="muted">{host}</span></div>
      <div class="wallet-row"><span>App key</span><span class="muted mono">{npubEncode(appKeyOf(wallet.conn)).slice(0, 20)}…</span></div>
      {confirm
        ? <div class="wallet-row"><span>Disconnect? You'll need the link again to zap.</span>
            <button type="button" class="small" onClick={() => setConfirm(false)}>Keep</button>
            <button type="button" class="small danger" onClick={() => disconnectWallet()}>Disconnect</button></div>
        : <button type="button" onClick={() => setConfirm(true)}>Disconnect wallet</button>}
    </section>
  )
}

/** The amounts one tap can be set to (plan §2b): the picker's first four, then any amount typed in. */
export const DEFAULT_ZAP_CHOICES = [21, 100, 500, 1_000]

/**
 * Zaps (plan §2b block 3): "Zap buttons on posts", the default amount, and which wallet pays. With no wallet it stays
 * on the page greyed out, with "Connect a wallet to zap", so people learn where zaps live.
 */
export function ZapsCard({ wallet }) {
  const none = !canPay(wallet)
  const nwc = wallet.status === "ready"
  const host = !nwc ? "" : (() => { try { return new URL(wallet.conn.relay).host } catch { return wallet.conn.relay } })()
  return (
    <section class="card wallet-card wallet-zaps" aria-labelledby="wallet-zaps-head" aria-disabled={none || undefined}
      style={none ? { opacity: 0.6 } : undefined}>
      <h3 id="wallet-zaps-head">Zaps</h3>
      {none && <p class="small">Connect a wallet to zap.</p>}
      <PostButtonsSwitch disabled={none} />
      <p id="zap-buttons-note" class="muted small">Shows ⚡ on posts, articles, audio and profiles. Zaps go straight from your wallet to the person.</p>
      <DefaultZap sats={wallet.defaultSats} disabled={none} />
      <PaysFrom wallet={wallet} host={host} none={none} />
    </section>
  )
}

function DefaultZap({ sats, disabled }) {
  const [value, setValue] = useState(String(sats))
  const [err, setErr] = useState("")
  useEffect(() => setValue(String(sats)), [sats])
  const save = async v => {
    setErr("")
    try { await setDefaultZap(v) } catch (e) { setErr(String(e?.message ?? e)); setValue(String(sats)) }
  }
  const current = zapDefault(sats)
  return (
    <div class="wallet-default-zap" role="group" aria-labelledby="default-zap-label" style={{ display: "flex", flexDirection: "column", gap: "8px" }}>
      <span id="default-zap-label">Default amount</span>
      <div class="zap-presets">
        {DEFAULT_ZAP_CHOICES.map(n => <button type="button" class={current === n ? "on" : ""} aria-pressed={current === n}
          disabled={disabled} onClick={() => save(n)}>{n.toLocaleString()}</button>)}
      </div>
      <label class="wallet-row"><span>Custom</span>
        <input class="wallet-sats" type="number" inputmode="numeric" min="1" max={MAX_ZAP_SATS} value={value} disabled={disabled}
          aria-label="Default zap in sats" onInput={e => setValue(e.currentTarget.value)} onBlur={() => save(value)}
          onKeyDown={e => e.key === "Enter" && e.currentTarget.blur()} />
        <span class="muted">sats</span></label>
      {err && <p class="error" role="alert">{err}</p>}
      <p class="muted small">A tap on ⚡ sends this much. Hold it to choose another amount.</p>
    </div>
  )
}

/** Which wallet pays zaps (WalletRules.payer): the only one, or with both a choice (the iPhone's "Pay zaps from"). */
function PaysFrom({ wallet, host, none }) {
  const yours = `Your wallet (${host})`
  if (none) return <div class="wallet-row"><span>Pays from</span><span class="muted">No wallet yet</span></div>
  // A stored built-in choice can stand without the wallet found here (other tab, still loading): keep the choice
  // in reach, so NWC can be picked back instead of every zap being refused.
  if (!((wallet.cashu || wallet.payer === "cashu") && wallet.status === "ready"))
    return <div class="wallet-row"><span>Pays from</span><span class="muted">{wallet.payer === "cashu" ? "Built-in wallet" : yours}</span></div>
  return (
    <fieldset class="wallet-pays-from">
      <legend>Pays from</legend>
      {[["cashu", "Built-in wallet"], ["nwc", yours]].map(([v, label]) => (
        <label class="wallet-row"><input type="radio" name="pays-from" value={v} checked={wallet.payer === v} onChange={() => choosePayer(v)} /><span>{label}</span></label>))}
    </fieldset>
  )
}
