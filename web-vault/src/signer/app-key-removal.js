// Deleting an account's key from this computer when it is signed out, removed or reset. The app asks once, in its own
// window ("Have you saved your key?"), before anything on the page stops or goes; a no changes nothing. Its yes is a
// token, and it deletes only the keys that yes was about, so nothing in the page can delete one without the question.
import { appAnsweredBefore, appError, appHello, askAppScreen } from "./app-channel.js"

/** No key here to ask about. */
const nothing = () => ({ pubkeys: [], token: "", deleted: new Set() })

/**
 * Asks about every one of `accounts` whose key the app has, however it signs in on this page: a key left behind by an
 * account that now signs another way would otherwise stay here for good. -> what was agreed, or null for a no. Throws
 * when the app doesn't answer and an account signs with it, or it answered this page before (it may have a key for one
 * that signs another way): nothing may go then.
 */
export async function agreeToRemove(accounts) {
  if (!accounts.length) return nothing()
  const app = await appHello()
  if (!app) {
    if (accounts.some(a => a.method === "app")) throw appError("no_answer", "The app didn't answer, so its key can't be deleted and nothing was changed. Quit Nostr Vault and open it again.")
    if (appAnsweredBefore()) throw appError("no_answer", "The app didn't answer, so we can't tell if it keeps a key for this account, and nothing was changed. Try again, or quit Nostr Vault and open it again.")
    return nothing()
  }
  const pubkeys = accounts.map(a => a.pubkey).filter(pk => app.keys.includes(pk))
  if (!pubkeys.length) return nothing()
  try {
    const { token } = await askAppScreen("signout", { pubkeys })
    if (typeof token !== "string" || !token) throw appError("internal")
    return { pubkeys, token, deleted: new Set() }
  } catch (e) {
    if (e?.appCode === "cancelled" || e?.appCode === "declined") return null
    throw e
  }
}

/** Deletes the agreed keys, or only those of `only`. One already gone isn't asked for again, so this can be retried. */
export async function removeAgreed(agreed, only = agreed.pubkeys) {
  for (const pubkey of agreed.pubkeys) {
    if (!only.includes(pubkey) || agreed.deleted.has(pubkey)) continue
    try { await askAppScreen("delete", { pubkey, token: agreed.token }) } catch (e) {
      throw appError(e?.appCode, "The key on this computer wasn't deleted. Try again, or quit Nostr Vault and open it again.")
    }
    agreed.deleted.add(pubkey)
  }
}
