// A visitor who isn't signed in (boot.jsx): Welcome on its own first, the rest of the guest screens (sign-in, Create
// an account, a shared post: GuestApp) once it is drawn, and the app's own start of the theme, accent and back-depth
// (main.jsx starts them again on sign-in; each only repaints or re-reads what is already set).
import { render } from "preact"
import { WelcomeScreen } from "../screens/WelcomeScreen.jsx"
import { startNavDepth } from "../components/nav-depth.js"
import { startAppearance } from "../net/appearance.js"
import { startAccent } from "../net/accent.js"
import { startPostStyle } from "../net/post-style.js"
import { startSolidButtons } from "../net/solid-buttons.js"

/** The guest's home address: Welcome. Anything else (a shared post, a person, an app address) is GuestApp's. */
export const isHome = hash => !hash || hash === "#" || hash === "#/"

/** Draws the guest screens in `el`. `app()` imports main.jsx: signing in hands it the new session and signer. */
export function startGuest(el, app, { guest = () => import("./GuestApp.jsx"), idle = globalThis.requestIdleCallback ?? (f => setTimeout(f, 1)) } = {}) {
  const bootHash = location.hash
  startNavDepth()
  startAppearance()
  startAccent()
  startPostStyle()
  startSolidButtons()
  const onSignedIn = signedIn => app().then(m => { render(null, el); m.start(signedIn) })
  const full = (startWith = null) => guest().then(({ GuestApp }) => {
    removeEventListener("hashchange", away)
    render(<GuestApp bootHash={bootHash} onSignedIn={onSignedIn} startWith={startWith} />, el)
  })
  const away = () => { if (!isHome(location.hash)) full() }
  if (!isHome(bootHash)) return full()
  addEventListener("hashchange", away)
  render(<WelcomeScreen onSignIn={() => full("signin")} onCreate={() => full("create")} />, el)
  idle(() => { guest() }) // fetched once Welcome is up, so a tap opens it at once
}
