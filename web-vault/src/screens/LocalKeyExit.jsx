// The one screen an account with a key kept in this browser (method "local", signer/local.js) gets now that the web app
// keeps no key (Logen 2026-12-20): copy the locked key (its ncryptsec, never a plain nsec), then sign out, which deletes
// the ncryptsec and the sealed copy from this browser (main.jsx signOut -> forgetThisBrowser -> clearSession). The app
// itself never starts for this account, so nothing here can sign.
import { useState } from "preact/hooks"
import { KeyCard } from "../components/KeyCard.jsx"
import { wellFormed, SAVED_KEY_USE, DAMAGED } from "../signer/local.js"

export const EXIT_TITLE = "Copy your locked key (ncryptsec), then sign out"
export const EXIT_WHY = "Nostr Vault on the web no longer keeps a secret key in the browser. Sign in again with a browser extension or a bunker, or just look around."
export const EXIT_CONFIRM = "Did you copy your locked key? Signing out deletes it from this browser, and nobody can get it back for you."

export function LocalKeyExit({ session, onSignOut }) {
  const [asking, setAsking] = useState(false)
  const key = wellFormed(session?.ncryptsec) ? session.ncryptsec : ""
  return (
    <main class="signin local-key-exit">
      <img src="./icon.svg" alt="" class="signin-logo" />
      <h1>{EXIT_TITLE}</h1>
      <p class="muted">{EXIT_WHY}</p>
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
        : <button class={key ? "primary" : "danger"} onClick={() => setAsking(true)}>Sign out</button>}
    </main>
  )
}
