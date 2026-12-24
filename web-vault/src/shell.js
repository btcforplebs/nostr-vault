// The site shell (website/shell.js): nostrvault.app opens this app full screen in a frame, and "What is Nostr Vault?"
// shrinks it into a phone on the marketing page. The shell is the same origin, so the app calls it directly.
// Opened on its own (nostrvault.app/vault/, an installed app), the same links go to the marketing page instead. A box
// (src/box/mode.js) serves only the app, with neither that page nor the docs, so there they open nostrvault.app's.
import { BOX } from "./box/mode.js"

/** A page of the site this app is on ("/docs/"), or on a box, the same page at nostrvault.app. */
export const sitePage = (path, box = BOX) => (box ? `https://nostrvault.app${path}` : path)

/** The shell this app is framed in, or null. */
function shell() {
  try { return window.parent !== window ? window.parent.nvShell ?? null : null } catch { return null }
}

export const inShell = () => !!shell()

/** Show the marketing page around the app (`anchor`: a section of it, as "platforms"). */
export function learn(anchor = "") {
  const s = shell()
  if (s) return s.learn(anchor)
  const page = sitePage(`/#${anchor || "about"}`)
  if (BOX) open(page, "_blank", "noopener")
  else location.assign(page)
}

/** Some extensions only reach the top page, not a frame in it: the shell's window.nostr, if the app has none. */
export function shellNostr() {
  try { return window.parent !== window && shell() ? window.parent.nostr : undefined } catch { return undefined }
}
