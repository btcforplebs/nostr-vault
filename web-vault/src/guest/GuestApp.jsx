// Someone who isn't signed in: the welcome screen, and from it (or a shared link) a post or a person as the app draws
// them, read from public relays into memory. A bar offers sign-in; signing in keeps the address, so the app opens on the same post. Any other address
// shows the welcome screen.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { ThreadScreen, PersonScreen } from "../screens/lazy-screens.js"
import { SignInScreen } from "../screens/SignInScreen.jsx"
import { WelcomeScreen } from "../screens/WelcomeScreen.jsx"
import { useAppKeys } from "../components/AppKeySignIn.jsx"
import { unusedKeys } from "../signer/app.js"
import { learn } from "../shell.js"
import { setActionContext } from "../net/actions.js"
import { setQuoteSource } from "../net/quotes.js"
import { guestContext, guestPerson, guestRelays, guestTarget } from "./guest.js"
import { guestPostDeleted } from "./deleted.js"
import { SkeletonRows } from "../components/FeedExtras.jsx"
import { inShownThread, threadKey } from "../components/thread-tap.js"
import "../styles/guest.css"

/** `bootHash`: the address the page opened with, before the desktop layout rewrote it (it carries the link's relay
 *  hints). `onSignedIn`: main.jsx's, which saves the session and starts the app (guest-boot.jsx hands it over). */
export function GuestApp({ bootHash, onSignedIn, startWith = null }) {
  const [hash, setHash] = useState(location.hash)
  // `startWith`: "signin" when Welcome, drawn on its own first (guest-boot.jsx), was tapped.
  const [signingIn, setSigningIn] = useState(startWith === "signin")
  const ctx = useMemo(() => guestContext(guestRelays(bootHash)), [])
  useEffect(() => {
    setActionContext(ctx)
    setQuoteSource({ vault: ctx.vault, relays: ctx.account.relays.read })
    const f = () => setHash(location.hash)
    addEventListener("hashchange", f)
    return () => removeEventListener("hashchange", f)
  }, [])
  const id = guestTarget(hash)
  const person = id ? null : guestPerson(hash)
  const lastId = useRef(null) // a hashtag or Message tapped from a post or a person: sign-in, with a way back
  if (id || person) lastId.current = id || person

  // Nothing of the post is drawn until we know its author didn't delete it. { id, deleted } once asked for this id.
  const [checked, setChecked] = useState(null)
  useEffect(() => {
    if (!id) return
    let live = true
    guestPostDeleted(id, ctx.account.relays.read).then(deleted => { if (live) setChecked({ id, deleted }) }, () => { if (live) setChecked({ id, deleted: false }) })
    return () => { live = false }
  }, [id])


  const viewing = id || person
  // Any other app address (Message, a hashtag, an old link) needs an account: sign-in, with a way back.
  const home = !hash || hash === "#" || hash === "#/"
  // The Linux app has a key this page doesn't use yet, made or brought in while setting the vault up: sign-in, which
  // offers it, in place of Welcome's "Bring an account".
  const app = useAppKeys()
  useEffect(() => { if (home && app && unusedKeys(app.keys).length) setSigningIn(true) }, [app])
  if (signingIn || (!viewing && !home)) {
    const back = signingIn ? () => setSigningIn(false) : lastId.current ? () => history.back() : () => { location.hash = "#/" }
    return (
      <>
        <div class="guest-back"><button class="small" onClick={back}>‹ Back</button></div>
        <SignInScreen onSignedIn={onSignedIn} />
      </>
    )
  }
  if (!viewing) return <WelcomeScreen onSignIn={() => setSigningIn(true)} />
  return (
    <div class="app guest-app">
      {person ? <PersonScreen key={person} ctx={ctx} pubkey={person} />
        // A post of the thread on screen is drawn already: the screen stays while it is asked about.
        : checked?.id !== id && !inShownThread(id) ? <main class="screen"><SkeletonRows count={2} label="Opening the post…" /></main>
        : checked?.id === id && checked.deleted ? <main class="screen"><p class="empty">This post was deleted by its author.</p></main>
        : <ThreadScreen key={threadKey(id)} ctx={ctx} id={id} />}
      <div class="guest-bar" role="region" aria-label="Guest">
        <a class="button small guest-home" href="#/" aria-label="Home" title="Home">‹</a>
        <span class="guest-note">Viewing as a guest</span>
        <button class="small" onClick={() => learn("platforms")}>Get the app</button>
        <button class="small primary" onClick={() => setSigningIn(true)}>Sign in</button>
      </div>
    </div>
  )
}
