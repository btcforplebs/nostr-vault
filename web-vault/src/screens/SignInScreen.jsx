// Sign-in: a NIP-07 extension or a NIP-46 bunker, or read-only; in the Linux app, a key the app keeps (AppKeySignIn.jsx). No secret key, plain or password-locked, is ever typed
// into or kept by this page (signer/local.js: the web app keeps no key, Logen 2026-12-20).
// The same options add an account on the Accounts screen; accounts this browser already remembers are listed first.
import { useEffect, useState } from "preact/hooks"
import { findExtension, extensionSignIn } from "../signer/nip07.js"
import { bunkerSignIn, cleanBunkerInput } from "../signer/nip46.js"
import { ReadOnlySignIn } from "../components/ReadOnlySignIn.jsx"
import { NostrConnectSignIn } from "../components/NostrConnectSignIn.jsx"
import { GetExtension } from "../components/GetExtension.jsx"
import { GoButton } from "../components/GoButton.jsx"
import { canSeal } from "../signer/keyring.js"
import { BOX } from "../box/mode.js"
import { signerFor } from "../signer/index.js"
import { checkExtensionAccount } from "../signer/accounts.js"
import { checkAppAccount } from "../signer/app.js"
import { AppKeySignIn, useAppKeys } from "../components/AppKeySignIn.jsx"
import { loadAccounts } from "../session.js"
import { pool } from "../net/pool.js"
import { AuthPrompt } from "../components/AuthPrompt.jsx"
import { Avatar } from "../components/Avatar.jsx"
import { useProfile } from "../components/useProfile.js"
import { StorageNote, askToKeep } from "../components/StorageNote.jsx"
import { learn } from "../shell.js"
import "../styles/accounts.css"
import { accountName, methodLabel } from "../components/account-label.js"

export function SignInScreen({ onSignedIn }) {
  const [saved] = useState(loadAccounts)
  const [err, setErr] = useState("")
  const [busy, setBusy] = useState("")
  const app = useAppKeys()
  // After sign-in, ask the browser to keep its copy. Not awaited: a browser that asks the user must not hold up
  // sign-in. The Relay screen shows the answer.
  const signedIn = r => { onSignedIn(r); askToKeep() }
  const resume = account => async () => {
    setBusy(account.pubkey); setErr("")
    try {
      if (account.method === "nip07") await checkExtensionAccount(account)
      if (account.method === "app") await checkAppAccount(account)
      signedIn({ signer: signerFor(account, pool), session: account })
    } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy("") }
  }

  return (
    <main class="signin">
      <img src="./icon.svg" alt="" class="signin-logo" />
      {/* The iPhone's UseNostrKeyStep heading. */}
      <h1>Who are you on Nostr?</h1>
      <p class="muted">{app ? "Your secret key stays in your signer app, or in this app if you keep it on this computer." : "Your secret key stays in your signer app."}</p>
      {cameForPost() && <p class="signin-for-post">Sign in to reply, like or zap the post you opened. Just looking works too.</p>}
      {saved.length > 0 && <div class="saved-accounts">
        {saved.map(a => <SavedAccount key={a.pubkey} account={a} busy={busy === a.pubkey} disabled={!!busy} onClick={resume(a)} />)}
        <p class="muted small">Or sign in as someone else:</p>
      </div>}
      <SignInOptions onSignedIn={signedIn} />
      <StorageNote />
      <p class="muted small signin-home">New to Nostr Vault? <a href="/#about" onClick={e => { e.preventDefault(); learn() }}>See what it is, and get the apps</a>.</p>
      {err && <p class="error">{err}</p>}
    </main>
  )
}

/** Opened from a shared post's page (nostrvault.app/thread/…), which links here with the post in the address. */
const cameForPost = () => /^#\/(thread\/|feed\?(.*&)?note=)[0-9a-f]{64}/.test(location.hash)

function SavedAccount({ account, busy, disabled, onClick }) {
  const p = useProfile(account.pubkey)
  return (
    <button class="person-row" disabled={disabled} onClick={onClick}>
      <Avatar pubkey={account.pubkey} size={40} />
      <span class="person-names">
        <span class="author-name">{busy ? "Signing in…" : `Continue as ${accountName(account, p)}`}</span>
        <span class="person-sub">{methodLabel(account)}</span>
      </span>
    </button>
  )
}

export { accountName, methodLabel }

/** A box opened at its home address, over plain http: the browser gives such a page no way to lock a signer app's
 *  connection, so the QR code and the bunker box could only fail there. */
const plainHttpBox = () => BOX && !canSeal()

/** The extension button and the bunker field. onSignedIn({ signer, session }). Also the Accounts screen's "Add". */
export function SignInOptions({ onSignedIn }) {
  const [hasExt, setHasExt] = useState(null) // null: still looking
  const [showHelp, setShowHelp] = useState(false)
  const [bunker, setBunker] = useState("")
  const [busy, setBusy] = useState("")
  const [err, setErr] = useState("")
  const app = useAppKeys()
  const plain = plainHttpBox()
  useEffect(() => { findExtension().then(e => setHasExt(!!e)) }, [])

  const run = (label, fn) => async () => {
    setBusy(label); setErr("")
    try { const got = await fn(); if (got) await onSignedIn(got) } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy("") }
  }

  // Two groups: signing in (signer app, bunker link, extension; the rarer ways folded under "More ways"), then a
  // divider and just looking, read-only. Each text box carries its own arrow button, so no greyed-out row waits under it.
  return (
    <>
      <div class="signin-group">
        <AppKeySignIn app={app} busy={busy} run={run} />
        {hasExt && <button class={app ? "" : "primary"} disabled={!!busy} onClick={run("ext", extensionSignIn)} aria-busy={busy === "ext" || undefined}>{busy === "ext" ? "Waiting for the extension…" : "Sign in with extension"}</button>}
        {plain && <p class="signin-phone">On a phone, use the Nostr Vault app. If you installed the Linux package on this box (not the Flatpak), connect the app by running <code>sudo nostr-vault-setup --pair</code> there. On the Flatpak, Umbrel, Start9 or Docker, sign in from a computer with a browser extension, or open this page at an <code>https</code> address.</p>}
        {/* One QR path for a signer app on the phone (Amber, Clave, nsec.app): the way in on a desktop with no extension. */}
        {!plain && <NostrConnectSignIn pool={pool} disabled={!!busy && busy !== "qr"} primary={hasExt === false && !app} onSignedIn={onSignedIn} onBusy={b => setBusy(b ? "qr" : "")} />}
        {!plain && <form class="bunker-signin" onSubmit={e => { e.preventDefault(); if (bunker.trim() && !busy) run("bunker", () => bunkerSignIn(bunker, pool))() }}>
          <label class="field">
            <span>Or paste a bunker link</span>
            <span class="field-inline">
              <input value={bunker} onInput={e => setBunker(e.currentTarget.value)} onPaste={e => { const t = e.clipboardData?.getData("text"); if (t) { e.preventDefault(); setBunker(cleanBunkerInput(t)) } }} placeholder="bunker://… or name@domain" autocapitalize="off" autocorrect="off" spellcheck={false} />
              <GoButton label="Connect bunker" disabled={!!busy || !bunker.trim()} busy={busy === "bunker"} />
            </span>
          </label>
          {busy === "bunker" && <p class="muted small field-status" aria-live="polite">Approve the connection in your signer…</p>}
        </form>}
        {/* No extension here: offered after the QR code and the bunker link, which need none. */}
        {hasExt === false && <details class="signin-more" open={showHelp || undefined}>
          <summary>More ways to sign in</summary>
          <div class="signin-more-body">
            {!showHelp && <button onClick={() => setShowHelp(true)}>Sign in with extension</button>}
            {showHelp && <GetExtension disabled={!!busy} bunker={!plain} onFound={() => { setHasExt(true); run("ext", extensionSignIn)() }} />}
          </div>
        </details>}
      </div>
      <div class="signin-or" role="separator"><span>or just look around</span></div>
      <ReadOnlySignIn disabled={!!busy} onSignedIn={onSignedIn} />
      <AuthPrompt />
      {err && <p class="error">{err}</p>}
    </>
  )
}

