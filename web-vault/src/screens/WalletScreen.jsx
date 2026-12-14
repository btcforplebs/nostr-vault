// Wallet & Zaps: the one place for the wallet and zaps (plan W-W1, RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2).
// The Profile bolt, the desktop sidebar and Settings › "Wallet & Zaps" all open this page. Blocks in Logen's order:
// the wallet (Nostr Wallet Connect, the only kind on the web: Zeus first, WalletConnect.jsx), then Zaps: the zap-buttons switch, the
// default amount and which wallet pays. The link is a key to the wallet's money: once saved it is never shown again,
// only which relay it uses and the key the wallet knows this app by (net/wallet.js says how it is kept).
import { useEffect, useState } from "preact/hooks"
import { useAutoLook } from "../components/auto-look.js"
import { npubEncode } from "nostr-tools/nip19"
import { useWallet } from "../components/ZapButton.jsx"
import { appKeyOf, disconnectWallet, getBalance, onPaid, rereadWallet, setDefaultZap, walletApp, zapDefault } from "../net/wallet.js"
import { PullIndicator, usePullToRefresh } from "../components/FeedExtras.jsx"
import { whenText } from "./WalletHistory.jsx"
import { walletErrorText } from "./wallet-read-text.js"
import { MAX_ZAP_SATS } from "../net/zaps.js"
import { autoOnZapButtons } from "../net/post-buttons.js"
import { PostButtonsSwitch } from "../components/PostButtonsSwitch.jsx"
import { actionContext } from "../net/actions.js"
import { WalletReceive } from "./WalletReceive.jsx"
import { WalletLightningAddress } from "./WalletLightningAddress.jsx"
import { WalletHistory } from "./WalletHistory.jsx"
import { WalletSend } from "./WalletSend.jsx"
import { WalletBackup } from "./WalletBackup.jsx"
import { Connect, testWalletUri } from "./WalletConnect.jsx"
import { Spinner, Waiting } from "../components/Loading.jsx"

// Linking a wallet lives in WalletConnect.jsx (Zeus first); testWalletUri stays importable from here.
export { testWalletUri }

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) import("../styles/wallet.css")

export function WalletScreen() {
  const wallet = useWallet()
  // A pull down from the top on a touch screen reads the balance and History again (the iPhone's .refreshable): what
  // "Open Minibits, then pull to refresh" asks for once Minibits is awake.
  const pull = usePullToRefresh(rereadWallet, { enabled: wallet.status === "ready" })
  // The first wallet turns zap buttons on, once (plan §2b); after that the switch below is the user's.
  useEffect(() => { if (wallet.status === "ready") autoOnZapButtons() }, [wallet.status])
  return (
    <main class="screen wallet">
      <PullIndicator pull={pull} busy={false} />
      <header class="screen-head"><h2>Wallet</h2></header>
      {wallet.status === "loading" ? <Waiting>Opening your wallet…</Waiting>
        // The iPhone's order (WalletLightningTab): the balance first, then the lightning address (shown and edited here,
        // not in Edit Profile: Logen 8064d0c2), Receive, Send and History; which wallet is linked, and Disconnect, come after.
        // With no wallet the address still shows under Connect: people can be zapped at it without one.
        : wallet.status === "ready" ? <><Connected wallet={wallet} /><WalletLightningAddress ctx={actionContext()} /><WalletReceive wallet={wallet} /><WalletSend wallet={wallet} /><WalletHistory wallet={wallet} /><Linked wallet={wallet} /></> : <><Connect /><WalletLightningAddress ctx={actionContext()} /></>}
      {/* The wallet saved on the user's Nostr account (WalletBackup.jsx): save this one there, or use the one saved. */}
      {wallet.status !== "loading" && <WalletBackup wallet={wallet} />}
      {wallet.status !== "loading" && <ZapsCard wallet={wallet} />}
    </main>
  )
}

/** The balance as the hero (WalletLightningTab balanceCard): "SPENDABLE", the sats large, a spinner while it reads and
 *  "--" when it can't. A read that fails keeps the last balance on screen, with how old it is (fit doc M2). Minibits
 *  gives what it can spend in one go, not its total, so the number is called what it is (M6). Exported for the
 *  test that it re-reads the balance after a payment (`balanceOf`: a fake there). */
export function Connected({ wallet, balanceOf = getBalance }) {
  const [balance, setBalance] = useState(null) // msat
  const [readAt, setReadAt] = useState(0) // when `balance` was read, unix seconds
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState(false)
  const got = b => { setBalance(b); setReadAt(Math.floor(Date.now() / 1000)); setErr("") }
  const refresh = async () => {
    setBusy(true); setErr("")
    try { got(await balanceOf(wallet.conn)) } catch (e) { setErr(walletErrorText(wallet.conn, e)) } finally { setBusy(false) }
  }
  useEffect(() => { setBalance(null); refresh() }, [wallet.conn])
  useEffect(() => onPaid(refresh), [wallet.conn])
  // No Refresh button (Logen 2026-11-04): the balance is read again on its own, quietly (no spinner over the number),
  // and when the page comes back to the front, as it does after the user opens Minibits.
  useAutoLook(async () => { if (!busy) got(await balanceOf(wallet.conn)) }, { every: 60_000 }, [wallet.conn])
  const app = walletApp(wallet.conn)
  return (
    <section class="card wallet-card wallet-hero" aria-label="Spendable balance">
      <div class="wallet-hero-head">
        <span class="wallet-bolt" aria-hidden="true">⚡</span><span class="wallet-hero-label">SPENDABLE</span>
        {busy && <Spinner label="Reading the balance" />}
      </div>
      {balance !== null ? <p class={`wallet-balance${err ? " stale" : ""}`}><span class="wallet-sats-big">{Math.floor(balance / 1000).toLocaleString()}</span> <span class="muted">sats</span></p>
        : !busy && <p class="wallet-balance"><span class="wallet-sats-big muted">--</span></p>}
      {err && balance !== null && readAt > 0 && <p class="muted small">Last read {Date.now() / 1000 - readAt < 60 ? "just now" : whenText(readAt)}</p>}
      {err && <p class="error" role="alert">{err}</p>}
      {err && <button type="button" class="small wallet-retry" onClick={rereadWallet} disabled={busy}>Try again</button>}
      {app === "minibits" && !err && <p class="muted small">Minibits shares what one mint can pay.</p>}
      {app === "zeus" && !err && <p class="muted small">Zeus shares what's left of the budget you gave Nostr Vault.</p>}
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
  const none = wallet.status !== "ready"
  const host = none ? "" : (() => { try { return new URL(wallet.conn.relay).host } catch { return wallet.conn.relay } })()
  return (
    <section class="card wallet-card wallet-zaps" aria-labelledby="wallet-zaps-head" aria-disabled={none || undefined}
      style={none ? { opacity: 0.6 } : undefined}>
      <h3 id="wallet-zaps-head">Zaps</h3>
      {none && <p class="small">Connect a wallet to zap.</p>}
      <PostButtonsSwitch disabled={none} />
      <p id="zap-buttons-note" class="muted small">Shows ⚡ on posts, articles, audio and profiles. Zaps go straight from your wallet to the person.</p>
      <DefaultZap sats={wallet.defaultSats} disabled={none} />
      <div class="wallet-row"><span>Pays from</span><span class="muted">{none ? "No wallet yet" : `Your wallet (${host})`}</span></div>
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
