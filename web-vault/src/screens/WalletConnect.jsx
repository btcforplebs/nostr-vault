// Linking a wallet on Wallet & Zaps (Nostr Wallet Connect), moved out of WalletScreen.jsx unchanged.
import { useState } from "preact/hooks"
import { WalletError, connectWallet, getBalance, parseWalletUri } from "../net/wallet.js"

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
