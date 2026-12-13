// Adding a wallet on Wallet & Zaps: Nostr Wallet Connect is the only way (Logen 2026-12-11, Tod 9d21b53c), and Zeus
// goes first, marked Recommended (Zeus fit doc, Logen 95ee7fc2): get it from a store, set it up, then paste its link.
// Any other NWC wallet, Minibits among them, comes below under "Other wallets". Both end in the same link form: the link
// is tested before it is kept (testWalletUri) and never shown again. The paste button used is saved with the link
// (connectWallet `app`), since a Zeus link can't be told from the link itself.
import { useState } from "preact/hooks"
import { WALLET_TEST_TIMEOUT_MS, WalletError, WalletTimeout, connectWallet, getBalance, isMinibits, parseWalletUri } from "../net/wallet.js"

/** Where to get Zeus: the same three links as the iPhone and Android apps (Zeus README; App Store id1456038895). */
export const ZEUS_STORES = [
  { id: "ios", label: "App Store", href: "https://apps.apple.com/us/app/zeus-ln/id1456038895" },
  { id: "android", label: "Google Play", href: "https://play.google.com/store/apps/details?id=app.zeusln.zeus" },
  { id: "zapstore", label: "Zapstore", href: "https://zapstore.dev/apps/naddr1qvzqqqr7pvpzqdxj75n57x2clnfvkfrrm2l2mhu2y8uy4njzg8dg3qprhuzueqy4qq8kzurs9eax2atnd3hzu7n9w4essgljvy" },
]

/** The Zeus tutorial, card for card and word for word as the iPhone and Android apps show it (TutorialContent.swift /
 *  TutorialContent.kt, Tory 7fa0aca5): keep all three in step. Zeus's own button names (its en.json). */
export const ZEUS_TUTORIAL = [
  { title: "Zaps need a wallet", body: "Nostr Vault sends zaps from a wallet app you choose. We suggest Zeus: it's free, and it grows with you, from a simple ecash wallet to your own node." },
  { title: "Set up Zeus", body: "Open Zeus and create a wallet. Write down your recovery words and keep them somewhere safe." },
  { title: "Add some sats", body: "Receive at least 1,000 sats in Zeus. The budget you give Nostr Vault can't be more than what's in Zeus." },
  { title: "Make the connection", body: "In Zeus, open Menu › Tools › Nostr Wallet Connect service › +. Name it Nostr Vault, choose Wallet Access, set Budget 1000, Budget Renewal Daily and Connection expiration Never. Tap Create Connection, then the copy icon." },
  { title: "Keep Zeus listening", body: "On iPhone, Zeus stays reachable in the background by playing a quiet sound and showing a Live Activity on the Lock Screen. Don't swipe it away, and open it once after a restart. On Android, turn on Persistent Mode in Zeus's Nostr Wallet Connect settings, then restart Zeus." },
  { title: "Paste it here", body: "Tap Paste link from Zeus. Nostr Vault says Connected within a few seconds." },
]
const card = title => ZEUS_TUTORIAL.find(c => c.title === title).body

/** Before a link is kept, ask the wallet for its balance (plan §2b): a typo'd or revoked link fails here, not on the
 *  first zap. A wallet that answers with an error (one that doesn't share its balance, say) still proves the link
 *  works. The wait is 45 s (fit doc M1): long enough for Minibits to wake from a push, and for a slow relay; Zeus
 *  usually answers in seconds. A link that never answers is still not kept (Logen e1101edd). `balanceOf`: a fake in
 *  tests. `app`: the paste button used ("zeus" names Zeus). Throws a message that never repeats the link. */
export async function testWalletUri(uri, balanceOf = getBalance, app) {
  const conn = parseWalletUri(uri)
  try { await balanceOf(conn, { timeoutMs: WALLET_TEST_TIMEOUT_MS }) } catch (e) {
    if (e instanceof WalletError) return
    if (e instanceof WalletTimeout) throw new Error(app === "zeus"
      ? "Zeus didn't answer, so the link wasn't saved. Open Zeus, leave it in the background (don't swipe it away), and try again. On Android, turn on Persistent Mode in Zeus too."
      : isMinibits(conn)
        ? "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
        : "Your wallet didn't answer, so the link wasn't saved. Open your wallet and try again.")
    throw new Error(`Couldn't reach that wallet: ${String(e?.message ?? e)} Check the link and try again.`)
  }
}

/** What the button says while the link is tested: Zeus by the button used; Minibits (by its relay) may need a push to
 *  wake it, which takes a while. */
export function checkingText(uri, app) {
  if (app === "zeus") return "Checking Zeus…"
  try { return isMinibits(parseWalletUri(uri)) ? "Waking up Minibits…" : "Checking the wallet…" } catch { return "Checking the wallet…" }
}

/** The clipboard's text when it is a wallet link, "" when it holds something else. Throws when the browser won't let
 *  the page read it (no permission, an older browser). `read`: a fake in tests. */
export async function pastedLink(read = () => globalThis.navigator.clipboard.readText()) {
  const text = String(await read() ?? "").trim()
  return text.toLowerCase().startsWith("nostr+walletconnect:") ? text : ""
}

/** The Zeus steps in Zeus's own words, shown again on the link form. */
export const ZEUS_HOW = card("Make the connection")

export function Connect() {
  // Nothing linked yet: Zeus first, other wallets below; the link form opens from either (`open`: which one).
  const [open, setOpen] = useState(null)
  if (!open) return (
    <section class="card wallet-card wallet-connect" aria-labelledby="wallet-connect-head">
      <div class="wallet-empty">
        <svg class="wallet-empty-icon" viewBox="0 0 24 24" width="32" height="32" aria-hidden="true"><path d="M13 2L4 14h7l-1 8 9-12h-7z" fill="currentColor" /><path d="M3 3l18 18" stroke="currentColor" stroke-width="2" stroke-linecap="round" /></svg>
        <h3 id="wallet-connect-head">No Wallet Connected</h3>
        <p class="muted small">Link a wallet to send and receive zaps.</p>
      </div>
      <Zeus onConnect={() => setOpen("zeus")} />
      <div class="wallet-other" role="group" aria-labelledby="wallet-other-head">
        <h4 id="wallet-other-head">Other wallets</h4>
        <p class="muted small">Alby Hub, Coinos, Minibits, Primal or any wallet with Nostr Wallet Connect.</p>
        <button type="button" onClick={() => setOpen("other")}>Connect another wallet</button>
      </div>
    </section>
  )
  return <LinkForm app={open} onCancel={() => setOpen(null)} />
}

/** Zeus, recommended: the tutorial's cards as steps, Get Zeus (the three stores) first, Connect Zeus last. */
function Zeus({ onConnect }) {
  const steps = ZEUS_TUTORIAL.slice(1)
  return (
    <div class="wallet-pick" role="group" aria-labelledby="zeus-head">
      <div class="wallet-pick-top">
        <span class="wallet-pick-icon" aria-hidden="true">⚡</span>
        <h4 id="zeus-head">Zeus</h4>
        <span class="wallet-badge">Recommended</span>
      </div>
      <p class="muted small">{card("Zaps need a wallet")}</p>
      <ol class="wallet-pick-steps">
        <li>
          <span class="wallet-pick-step">Get Zeus</span>
          <div class="wallet-pick-stores">
            {ZEUS_STORES.map(s => <a key={s.id} class="button small" href={s.href} target="_blank" rel="noopener noreferrer"
              aria-label={`Get Zeus on ${s.label} (opens in a new tab)`}>{s.label}</a>)}
          </div>
        </li>
        {steps.map((c, i) => (
          <li key={c.title}>
            <span class="wallet-pick-step">{c.title}</span>
            <p class="muted small">{c.body}</p>
            {i === steps.length - 1 && <button type="button" class="primary" onClick={onConnect}>Connect Zeus</button>}
          </li>
        ))}
      </ol>
    </div>
  )
}

function LinkForm({ app, onCancel }) {
  const zeus = app === "zeus"
  const [uri, setUri] = useState("")
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState(false)
  const connect = async link => {
    setBusy(true); setErr("")
    try { await testWalletUri(link, undefined, app); await connectWallet(link, { app }); setUri("") } catch (x) { setErr(String(x?.message ?? x)) } finally { setBusy(false) }
  }
  const save = e => { e.preventDefault(); connect(uri) }
  // One tap: read the link Zeus copied and connect with it (fit doc §4.1). The link never shows on screen.
  const paste = async () => {
    setErr("")
    let link
    try { link = await pastedLink() } catch { return setErr("This browser didn't let Nostr Vault read the clipboard. Paste the link in the box below.") }
    if (!link) return setErr("The clipboard doesn't hold a wallet link. In Zeus, tap the copy icon on the Nostr Vault connection, then come back.")
    setUri(link)
    connect(link)
  }
  const checking = checkingText(uri, app)
  return (
    <form class="card wallet-card" onSubmit={save}>
      <div class="wallet-form-top"><h3>{zeus ? "Connect Zeus" : "Wallet Connect"}</h3>
        <button type="button" class="small" onClick={onCancel} disabled={busy}>Back</button></div>
      {zeus && <p class="muted small">{ZEUS_HOW}</p>}
      {zeus && <button type="button" class="primary wallet-paste" onClick={paste} disabled={busy} aria-busy={busy || undefined}>
        {busy ? checking : "Paste link from Zeus"}</button>}
      <p class="muted small">{zeus ? "Or paste the nostr+walletconnect:// link here:" : "Paste a nostr+walletconnect:// link from your wallet."}</p>
      {/* A password field: the link spends money, so it isn't shown on screen or kept by the browser's autofill. */}
      <input class="wallet-uri" type="password" autofocus={!zeus} autocomplete="off" autocapitalize="off" spellcheck={false}
        placeholder="nostr+walletconnect://…" value={uri} onInput={e => setUri(e.currentTarget.value)} aria-label="Wallet connection link" />
      {err && <p class="error" role="alert">{err}</p>}
      {busy && <p class="muted small" role="status">{zeus ? "Zeus usually answers within a few seconds. Keep it open in the background."
        : checking === "Waking up Minibits…" ? "Minibits may take up to 45 seconds to wake up. Keep it installed and its notifications on." : "Asking your wallet for its balance…"}</p>}
      <button class={zeus ? "" : "primary"} disabled={busy || !uri.trim()} aria-busy={busy || undefined}>{zeus ? "Connect Zeus" : busy ? checking : "Connect wallet"}</button>
      <p class="muted small">The link stays in this browser and is deleted when you sign out. Its encryption only keeps it out of plain sight on this device: script on this page, or anyone who copies this browser's profile, can still read it. Anyone with the link can spend from the wallet, so give this app a connection with a spending limit.</p>
    </form>
  )
}
