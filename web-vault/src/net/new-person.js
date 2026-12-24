// What someone brand new sees after the Linux app makes their key (screens/new-person): name and photo, people to
// follow, relays. Who gets it, and what is kept so a closed app picks up where they left off.
//
// Only a key the app says it made itself counts, and only for its first week. Never a missing profile or follow list:
// a slow relay looks just like a new account, and an existing person's lists would be replaced. Three things keep that so:
// - the app says which keys it made and when (`made` on hello), and leaves a key out once it has signed a profile, a
//   follow list or a relay list for it, so this doesn't depend on what this page remembers;
// - everything signed here is dated at least a day before the key was made, and older the later it is finished
//   (screens/new-person/StartStep.jsx), so a list saved anywhere else always wins, even when no relay answers or this
//   computer's clock was up to a day ahead;
// - a relay that does show a list or a profile for the key ends the steps at once.
import { appHello } from "../signer/app-channel.js"
import { accountQuery } from "./sync.js"
import { holdsSecretKey } from "./secret-key-leak.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "./pool.js"

/** How long after the app made a key its owner still counts as new. */
export const NEW_FOR_S = 7 * 86400
const DONE = "done"
// Per account, so sign-out (haven/vault.js accountKeys) forgets it: "done", or how far they got.
const keyOf = pubkey => `nv-new-person:${pubkey}`
const read = (pubkey, storage) => { try { return storage.getItem(keyOf(pubkey)) } catch { return null } }

/** How far they got: { step, name, photo, picture, picked, relays, skipped }, or null. */
export function loadProgress(pubkey, storage = localStorage) {
  try { const p = JSON.parse(read(pubkey, storage) ?? "null"); return p && typeof p === "object" ? p : null } catch { return null }
}
export function saveProgress(pubkey, progress, storage = localStorage) {
  if (read(pubkey, storage) === DONE) return
  if (holdsSecretKey(progress.name)) progress = { ...progress, name: "" } // a key pasted in the name box is never kept
  try { storage.setItem(keyOf(pubkey), JSON.stringify(progress)) } catch {
    // No room for the photo: the rest is still kept.
    try { storage.setItem(keyOf(pubkey), JSON.stringify({ ...progress, photo: null })) } catch {}
  }
}

/** Whether this account could be a new person's: signed in with a key the app keeps, and not known to be past this. */
export const mayBeNew = (session, storage = localStorage) => session?.method === "app" && read(session.pubkey, storage) !== DONE

/** The steps are over for this account, finished or not needed: never shown again. */
export function endNewPerson(pubkey, storage = localStorage) {
  try { storage.setItem(keyOf(pubkey), DONE) } catch {}
}

/** Whether any relay has a profile, follow list or relay list for the key. Silence is "not that we know". */
const hasLists = pubkey => accountQuery(uniq([...DEFAULT_RELAYS, ...PROFILE_RELAYS]), pubkey).all.then(evs => evs.length > 0, () => false)

/**
 * Is this someone the app just made a key for? -> null (everyone else), or { at, existing }: when the key was made, and
 * whether a relay turned out to have something for it already.
 */
export async function newPerson(session, { hello = appHello, look = hasLists, now = Math.floor(Date.now() / 1000), storage = localStorage } = {}) {
  if (!mayBeNew(session, storage)) return null
  const app = await hello()
  if (!app) return null // not known: nothing is shown, and it is asked again next time
  const at = app.made.find(m => m.pubkey === session.pubkey)?.at
  if (at && at <= now && now - at < NEW_FOR_S) return { at, existing: look(session.pubkey) }
  if (!at) endNewPerson(session.pubkey, storage) // brought in, or past this: no need to ask again
  return null
}
