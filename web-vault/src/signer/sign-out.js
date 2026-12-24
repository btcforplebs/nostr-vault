// Signing out: this account, or every one (Settings › Reset Everything). The app is asked about a key it keeps before
// anything stops (app-key-removal.js), so Cancel leaves the page running with its storage, key, block list and log as
// they were. main.jsx hands in the page's own parts.
import { agreeToRemove, removeAgreed } from "./app-key-removal.js"

const words = e => String(e?.message ?? e)
let asking = false // a second click while the app's question is up asks nothing more

/**
 * `page`: { stop(): logging and the block list, wipe(all, agreed) -> { failed, revokeFailed }, show(state) for the
 * sign-out screen, restart(), refuse(text): why sign-out didn't start }.
 */
export async function signOut({ all, session, accounts, signer }, page) {
  if (asking) return
  asking = true
  let agreed
  try { agreed = await agreeToRemove(all ? accounts : [session]) } catch (e) { return page.refuse(words(e)) } finally { asking = false }
  if (!agreed) return
  page.show({ busy: true, all, agreed })
  page.stop()
  let revoked = null
  try {
    // A bunker is asked to drop this browser's grant; null means there was no grant to drop (extension).
    revoked = signer?.revoke ? await signer.revoke() : (signer?.close?.(), null)
    const { failed, revokeFailed } = await wipe({ all, agreed }, page)
    if (revokeFailed) revoked = false
    if (failed.length || revoked === false) page.show({ failed, revoked, all, agreed })
    else page.restart()
  } catch (e) {
    page.show({ failed: [], revoked, all, agreed, error: words(e), kept: e?.kept })
  }
}

/** The sign-out screen's Try again. `leaving`: what it shows. */
export async function retrySignOut(leaving, page) {
  page.show({ ...leaving, busy: true, error: "" })
  try {
    const { failed } = await wipe(leaving, page)
    page.show({ ...leaving, busy: false, error: "", kept: false, failed })
  } catch (e) {
    page.show({ ...leaving, busy: false, error: words(e), kept: e?.kept })
  }
}

/** The key first: while it can't be deleted, nothing else goes. `kept`: nothing has been deleted at all. */
async function wipe({ all, agreed }, page) {
  try { await removeAgreed(agreed) } catch (e) { throw Object.assign(e, { kept: !agreed.deleted.size }) }
  const { failed, revokeFailed = 0 } = await page.wipe(all, agreed)
  return { failed, revokeFailed }
}
