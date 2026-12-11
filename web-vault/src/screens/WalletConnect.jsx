// Adding a wallet on Wallet & Zaps: Nostr Wallet Connect is the only way (Logen 2026-12-11, Tod 9d21b53c), and Minibits
// goes first, marked Recommended: get it from a store, then connect it. Any other NWC wallet comes below as "Other
// wallet". Both end in the same link form: the link is tested before it is kept (testWalletUri) and never shown again.
import { useState } from "preact/hooks"
import { WalletError, connectWallet, getBalance, parseWalletUri } from "../net/wallet.js"

/** Where to get Minibits, as minibits.cash links them (checked 2026-12-11). */
export const MINIBITS_STORES = [
  { id: "ios", label: "App Store", href: "https://apps.apple.com/us/app/minibits/id6744454479" },
  { id: "android", label: "Google Play", href: "https://play.google.com/store/apps/details?id=com.minibits_wallet" },
  { id: "zapstore", label: "Zapstore", href: "https://zapstore.dev/apps/com.minibits_wallet" },
]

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

export function Connect() {
  // Nothing linked yet: Minibits first, other wallets below; the link form opens from either (`open`: which one).
  const [open, setOpen] = useState(null)
  if (!open) return (
    <section class="card wallet-card wallet-connect" aria-labelledby="wallet-connect-head">
      <div class="wallet-empty">
        <svg class="wallet-empty-icon" viewBox="0 0 24 24" width="32" height="32" aria-hidden="true"><path d="M13 2L4 14h7l-1 8 9-12h-7z" fill="currentColor" /><path d="M3 3l18 18" stroke="currentColor" stroke-width="2" stroke-linecap="round" /></svg>
        <h3 id="wallet-connect-head">No Wallet Connected</h3>
        <p class="muted small">Link a wallet to send and receive zaps.</p>
      </div>
      <Minibits onConnect={() => setOpen("minibits")} />
      <div class="wallet-other" role="group" aria-labelledby="wallet-other-head">
        <h4 id="wallet-other-head">Other wallet</h4>
        <p class="muted small">Alby Hub, Coinos, Primal, Zeus or any wallet with Nostr Wallet Connect.</p>
        <button type="button" onClick={() => setOpen("other")}>Connect another wallet</button>
      </div>
    </section>
  )
  return <LinkForm minibits={open === "minibits"} onCancel={() => setOpen(null)} />
}

/** Minibits, recommended: 1 Get it (the three stores), 2 Connect it. */
function Minibits({ onConnect }) {
  return (
    <div class="minibits" role="group" aria-labelledby="minibits-head">
      <div class="minibits-top">
        <span class="minibits-icon" aria-hidden="true">⚡</span>
        <h4 id="minibits-head">Minibits</h4>
        <span class="wallet-badge">Recommended</span>
      </div>
      <p class="muted small">A free bitcoin wallet for your phone, with zaps built in.</p>
      <ol class="minibits-steps">
        <li>
          <span class="minibits-step">Get Minibits</span>
          <div class="minibits-stores">
            {MINIBITS_STORES.map(s => <a key={s.id} class="button small" href={s.href} target="_blank" rel="noopener noreferrer"
              aria-label={`Get Minibits on ${s.label} (opens in a new tab)`}>{s.label}</a>)}
          </div>
        </li>
        <li>
          <span class="minibits-step">Connect Minibits</span>
          <p class="muted small">In Minibits, open Settings › Nostr Wallet Connect, add a connection and copy its link.</p>
          <button type="button" class="primary" onClick={onConnect}>Connect Minibits</button>
        </li>
      </ol>
    </div>
  )
}

function LinkForm({ minibits, onCancel }) {
  const [uri, setUri] = useState("")
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState(false)
  const save = async e => {
    e.preventDefault()
    setBusy(true); setErr("")
    try { await testWalletUri(uri); await connectWallet(uri); setUri("") } catch (x) { setErr(String(x?.message ?? x)) } finally { setBusy(false) }
  }
  return (
    <form class="card wallet-card" onSubmit={save}>
      <div class="wallet-form-top"><h3>{minibits ? "Connect Minibits" : "Wallet Connect"}</h3>
        <button type="button" class="small" onClick={onCancel} disabled={busy}>Back</button></div>
      <p class="muted small">{minibits
        ? "Paste the nostr+walletconnect:// link you copied from Minibits (Settings › Nostr Wallet Connect)."
        : "Paste a nostr+walletconnect:// link from your wallet."}</p>
      {/* A password field: the link spends money, so it isn't shown on screen or kept by the browser's autofill. */}
      <input class="wallet-uri" type="password" autofocus autocomplete="off" autocapitalize="off" spellcheck={false}
        placeholder="nostr+walletconnect://…" value={uri} onInput={e => setUri(e.currentTarget.value)} aria-label="Wallet connection link" />
      {err && <p class="error" role="alert">{err}</p>}
      <button class="primary" disabled={busy || !uri.trim()} aria-busy={busy || undefined}>{busy ? "Checking the wallet…" : minibits ? "Connect Minibits" : "Connect wallet"}</button>
      <p class="muted small">The link stays in this browser and is deleted when you sign out. Its encryption only keeps it out of plain sight on this device: script on this page, or anyone who copies this browser's profile, can still read it. Anyone with the link can spend from the wallet, so give this app a connection with a spending limit.</p>
    </form>
  )
}
