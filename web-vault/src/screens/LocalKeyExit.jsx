// The one screen an account with a key kept in this browser (method "local", signer/local.js) gets now that the web app
// keeps no key (Logen 2026-12-20): copy the locked key (its ncryptsec, never a plain nsec), then sign out, which deletes
// the ncryptsec and the sealed copy from this browser (main.jsx signOut -> forgetThisBrowser -> clearSession). The app
// itself never starts for this account, so nothing here can sign.
// In the Linux app the key can move instead: "Move it into the app" hands the app the locked key, and the account signs
// with the app from then on, with its notes, drafts and settings as they were (signer/app.js moveKeyToApp).
import { useState } from "preact/hooks"
import "../styles/accounts.css"
import { KeyCard } from "../components/KeyCard.jsx"
import { useAppKeys } from "../components/AppKeySignIn.jsx"
import { moveKeyToApp } from "../signer/app.js"
import { wellFormed, SAVED_KEY_USE, DAMAGED } from "../signer/local.js"

export const EXIT_TITLE = "Copy your locked key (ncryptsec), then sign out"
export const EXIT_WHY = "Nostr Vault on the web no longer keeps a secret key in the browser. Sign in again with a browser extension or a bunker, or just look around."
export const EXIT_CONFIRM = "Did you copy your locked key? Signing out deletes it from this browser, and nobody can get it back for you."

export const MOVE_TITLE = "Move your key into the app"
export const MOVE_WHY = "Nostr Vault no longer keeps a secret key in the web page. The app can keep it on this computer, locked with your password. Your notes, drafts and settings stay."

export function LocalKeyExit({ session, onSignOut, reload = () => location.reload() }) {
  const [asking, setAsking] = useState(false)
  const [moving, setMoving] = useState(false)
  const [err, setErr] = useState("")
  const app = useAppKeys()
  const key = wellFormed(session?.ncryptsec) ? session.ncryptsec : ""
  const canMove = !!app && !!key
  const move = async () => {
    setMoving(true); setAsking(false); setErr("")
    try { if (await moveKeyToApp(session)) return reload() } catch (e) { setErr(String(e?.message ?? e)) }
    setMoving(false)
  }
  return (
    <main class="signin local-key-exit">
      <img src="./icon.svg" alt="" class="signin-logo" />
      <h1>{canMove ? MOVE_TITLE : EXIT_TITLE}</h1>
      <p class="muted">{canMove ? MOVE_WHY : EXIT_WHY}</p>
      {canMove && <>
        <button class="primary" disabled={moving} onClick={move} aria-busy={moving || undefined}>{moving ? "Waiting for the app's window…" : "Move it into the app"}</button>
        {err && <p class="error" role="alert">{err}</p>}
        <div class="signin-or" role="separator"><span>or copy it and sign out</span></div>
      </>}
      {key
        ? <KeyCard title="Locked key" caption={`Your secret key, locked with your password. ${SAVED_KEY_USE}`} value={key} />
        : <p class="error" role="alert">{DAMAGED}</p>}
      {asking
        ? <div class="card">
            <p>{key ? EXIT_CONFIRM : "Sign out of this account here?"}</p>
            <div class="row">
              <button class="danger" onClick={() => onSignOut()}>Sign out and delete the key</button>
              <button onClick={() => setAsking(false)}>Back</button>
            </div>
          </div>
        : <button class={canMove ? "" : key ? "primary" : "danger"} disabled={moving} onClick={() => setAsking(true)}>Sign out</button>}
    </main>
  )
}
