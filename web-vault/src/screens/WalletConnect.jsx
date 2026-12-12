// Adding a wallet on Wallet & Zaps: Nostr Wallet Connect is the only way (Logen 2026-12-11, Tod 9d21b53c), and Minibits
// goes first, marked Recommended: get it from a store, then connect it. Any other NWC wallet comes below as "Other
// wallet". Both end in the same link form: the link is tested before it is kept (testWalletUri) and never shown again.
import { useState } from "preact/hooks"
import { WALLET_TEST_TIMEOUT_MS, WalletError, WalletTimeout, connectWallet, getBalance, isMinibits, parseWalletUri } from "../net/wallet.js"

/** Where to get Minibits, as minibits.cash links them (checked 2026-12-11). */
export const MINIBITS_STORES = [
  { id: "ios", label: "App Store", href: "https://apps.apple.com/us/app/minibits/id6744454479" },
  { id: "android", label: "Google Play", href: "https://play.google.com/store/apps/details?id=com.minibits_wallet" },
  { id: "zapstore", label: "Zapstore", href: "https://zapstore.dev/apps/com.minibits_wallet" },
]

/** Before a link is kept, ask the wallet for its balance (plan §2b): a typo'd or revoked link fails here, not on the
 *  first zap. A wallet that answers with an error (one that doesn't share its balance, say) still proves the link
 *  works. The wait is 45 s, long enough for Minibits to wake from a push (fit doc M1); a link that never answers is
 *  still not kept (Logen e1101edd). `balanceOf`: a fake in tests. Throws a message that never repeats the link. */
export async function testWalletUri(uri, balanceOf = getBalance) {
  const conn = parseWalletUri(uri)
  try { await balanceOf(conn, { timeoutMs: WALLET_TEST_TIMEOUT_MS }) } catch (e) {
    if (e instanceof WalletError) return
    if (e instanceof WalletTimeout) throw new Error(isMinibits(conn)
      ? "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
      : "Your wallet didn't answer, so the link wasn't saved. Open your wallet and try again.")
    throw new Error(`Couldn't reach that wallet: ${String(e?.message ?? e)} Check the link and try again.`)
  }
}

/** What the button says while the link is tested: Minibits may need a push to wake it, which takes a while. */
export function checkingText(uri) {
  try { return isMinibits(parseWalletUri(uri)) ? "Waking up Minibits…" : "Checking the wallet…" } catch { return "Checking the wallet…" }
}

/** The clipboard's text when it is a wallet link, "" when it holds something else. Throws when the browser won't let
 *  the page read it (no permission, an older browser). `read`: a fake in tests. */
export async function pastedLink(read = () => globalThis.navigator.clipboard.readText()) {
  const text = String(await read() ?? "").trim()
  return text.toLowerCase().startsWith("nostr+walletconnect:") ? text : ""
}

/** The Minibits steps in Minibits' own words (its en.json, fit doc §5 Card 4). "(icon)": a button with no text. */
export const MINIBITS_HOW = "In Minibits, open the Settings tab › Nostr Wallet Connect › Add. Name it Nostr Vault, set a daily limit (1,000 sats is plenty) and tap Save. Then tap the QR icon on the new row and tap the copy icon."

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
          <p class="muted small">{MINIBITS_HOW}</p>
          <p class="muted small">No Add button? Minibits needs app notifications on (Settings tab › App notifications): that's how it answers while it's closed.</p>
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
  const connect = async link => {
    setBusy(true); setErr("")
    try { await testWalletUri(link); await connectWallet(link); setUri("") } catch (x) { setErr(String(x?.message ?? x)) } finally { setBusy(false) }
  }
  const save = e => { e.preventDefault(); connect(uri) }
  // One tap: read the link Minibits copied and connect with it (fit doc §4.1). The link never shows on screen.
  const paste = async () => {
    setErr("")
    let link
    try { link = await pastedLink() } catch { return setErr("This browser didn't let Nostr Vault read the clipboard. Paste the link in the box below.") }
    if (!link) return setErr("The clipboard doesn't hold a wallet link. In Minibits, tap the copy icon on the Nostr Vault connection, then come back.")
    setUri(link)
    connect(link)
  }
  return (
    <form class="card wallet-card" onSubmit={save}>
      <div class="wallet-form-top"><h3>{minibits ? "Connect Minibits" : "Wallet Connect"}</h3>
        <button type="button" class="small" onClick={onCancel} disabled={busy}>Back</button></div>
      {minibits && <p class="muted small">{MINIBITS_HOW}</p>}
      {minibits && <button type="button" class="primary wallet-paste" onClick={paste} disabled={busy} aria-busy={busy || undefined}>
        {busy ? checkingText(uri) : "Paste link from Minibits"}</button>}
      <p class="muted small">{minibits ? "Or paste the nostr+walletconnect:// link here:" : "Paste a nostr+walletconnect:// link from your wallet."}</p>
      {/* A password field: the link spends money, so it isn't shown on screen or kept by the browser's autofill. */}
      <input class="wallet-uri" type="password" autofocus={!minibits} autocomplete="off" autocapitalize="off" spellcheck={false}
        placeholder="nostr+walletconnect://…" value={uri} onInput={e => setUri(e.currentTarget.value)} aria-label="Wallet connection link" />
      {err && <p class="error" role="alert">{err}</p>}
      {busy && <p class="muted small" role="status">{checkingText(uri) === "Waking up Minibits…" ? "Minibits may take up to 45 seconds to wake up. Keep it installed and its notifications on." : "Asking your wallet for its balance…"}</p>}
      <button class={minibits ? "" : "primary"} disabled={busy || !uri.trim()} aria-busy={busy || undefined}>{minibits ? "Connect Minibits" : busy ? checkingText(uri) : "Connect wallet"}</button>
      <p class="muted small">The link stays in this browser and is deleted when you sign out. Its encryption only keeps it out of plain sight on this device: script on this page, or anyone who copies this browser's profile, can still read it. Anyone with the link can spend from the wallet, so give this app a connection with a spending limit.</p>
    </form>
  )
}
