// Sign in with a key the Linux app keeps on this computer (signer/app.js): one button for each key it already has that
// this page has no sign-in for, and "Keep a key on this computer", which opens the app's own window to make a key or
// bring one in. The page has no key box. `app` is useAppKeys' answer: with no app there, nothing is drawn.
import { useEffect, useState } from "preact/hooks"
import { appHello } from "../signer/app-channel.js"
import { appSignIn, unusedKeys, withAppKey } from "../signer/app.js"
import { Avatar } from "./Avatar.jsx"
import { useProfile } from "./useProfile.js"
import { accountName, methodLabel } from "./account-label.js"

/** The app and the keys it has, or null while it hasn't answered (and always, outside the Linux app). */
export function useAppKeys() {
  const [app, setApp] = useState(null)
  useEffect(() => { let live = true; appHello().then(a => { if (live) setApp(a) }); return () => { live = false } }, [])
  return app
}

/** `run(label, fn)`: SignInOptions' own, so its buttons and errors work as for the other ways in. */
export function AppKeySignIn({ app, busy, run }) {
  if (!app) return null
  const unused = unusedKeys(app.keys)
  return (
    <>
      {unused.length > 0 && <div class="saved-accounts">
        {unused.map(pk => <KeyHere key={pk} pubkey={pk} busy={busy === pk} disabled={!!busy} onClick={run(pk, () => withAppKey(pk))} />)}
      </div>}
      <button class="primary" disabled={!!busy} onClick={run("app", appSignIn)} aria-busy={busy === "app" || undefined}>{busy === "app" ? "Waiting for the app's window…" : "Keep a key on this computer"}</button>
      <p class="muted small app-key-note">Make a new key or bring in yours. It's locked with your password, and this page never sees it.</p>
    </>
  )
}

function KeyHere({ pubkey, busy, disabled, onClick }) {
  const account = { pubkey, method: "app" }, p = useProfile(pubkey)
  return (
    <button class="person-row" disabled={disabled} onClick={onClick}>
      <Avatar pubkey={pubkey} size={40} />
      <span class="person-names">
        <span class="author-name">{busy ? "Signing in…" : `Continue as ${accountName(account, p)}`}</span>
        <span class="person-sub">{methodLabel(account)}</span>
      </span>
    </button>
  )
}
