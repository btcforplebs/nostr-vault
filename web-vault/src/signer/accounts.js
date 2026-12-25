// The accounts this browser remembers (session.js keeps the list): switching to one, and removing one that isn't
// signed in. Signing the active account out is main.jsx's signOut (vault.js forgetThisBrowser).
import { loadSession, saveSession, forgetAccount, checkedPubkey } from "../session.js"
import { storeNames, forgetAccountKeys } from "../haven/vault.js"
import { mediaShapes } from "../net/media-shapes.js"
import { clearGridShapes } from "../net/media-mosaic.js"
import { askBeforeSwitch } from "../net/unsent.js"
import { findExtension } from "./nip07.js"
import { bunkerSigner } from "./nip46.js"
import { checkAppAccount } from "./app.js"
import { agreeToRemove, removeAgreed } from "./app-key-removal.js"

/**
 * Before switching to an extension account: the extension must be signed in as that account now, or every post would
 * be signed by someone else. Throws a message the screen shows.
 */
export async function checkExtensionAccount(account, find = findExtension) {
  const ext = await find()
  if (!ext) throw new Error("No Nostr extension found in this browser. This account signs with one.")
  if (checkedPubkey(await ext.getPublicKey()) !== account.pubkey) throw new Error("Your extension is signed in as a different account. Switch accounts in the extension, then try again.")
}

/**
 * Switch: stop this account's Haven, close its signer, make `account` active, and reload into it. Writing the session
 * is also what makes this page's other tabs stop and reload (vault.js onSignedOutElsewhere).
 */
export async function switchAccount({ account, vault, signer, storage = localStorage, reload = () => location.replace(location.pathname) }) {
  askBeforeSwitch() // a message that hasn't gone out would be lost
  if (account.method === "nip07") await checkExtensionAccount(account)
  if (account.method === "app") await checkAppAccount(account)
  await vault?.haven.stop().catch(() => {})
  signer?.close?.()
  saveSession(account, storage)
  reload()
}

/**
 * The active account signed in again, another way (Accounts › Add Account): `session` becomes how it signs, and the page
 * reloads into it, as a switch does. Only remembering it left this page, and every reload, on the old sign-in (web bug
 * hunt 2026-12-22, #35). Nothing is saved when the extension has moved to another account since, or when another tab
 * has. A read-only sign-in takes nothing away from the account: false, and nothing changes. -> whether it switched
 */
export async function updateSignIn({ session, vault, signer, storage = localStorage, ...rest }) {
  if (session.method === "readonly") return false
  if (loadSession(storage)?.pubkey !== session.pubkey) throw new Error("Another tab switched accounts, so this sign-in wasn't changed. Reload the page and try again.")
  await switchAccount({ account: session, vault, signer, storage, ...rest })
  return true
}

/**
 * Remove an account that isn't the active one. A key the Linux app keeps for it goes too, once the app has asked (or
 * `agreed` says it has: Reset Everything asks for all at once); a no changes nothing. Then its bunker is asked to drop
 * this browser's grant, its relay stores here are deleted, and it is forgotten.
 * -> { failed: store names not deleted, revoked: true | false | null (no bunker), cancelled: true after a no }
 * Its stores aren't open (only the active account's Haven runs), unless another tab is mid-switch.
 */
export async function removeAccount({ account, pool, storage = localStorage, idb = indexedDB, waitMs = 5000, signerFor = bunkerSigner, session = globalThis.sessionStorage, agreed }) {
  if (loadSession(storage)?.pubkey === account.pubkey) throw new Error("That's the account you're using. Sign out instead.")
  agreed ??= await agreeToRemove([account])
  if (!agreed) return { failed: [], revoked: null, cancelled: true }
  await removeAgreed(agreed, [account.pubkey])
  const revoked = account.method === "nip46" ? await signerFor(account, pool, storage).revoke() : null
  forgetAccount(account.pubkey, storage)
  forgetAccountKeys(account.pubkey, { storage, session })
  mediaShapes.clear({ from: storage }) // whose pictures they were isn't kept, so all go
  clearGridShapes({ from: storage })
  const failed = []
  await Promise.all((await storeNames(account.pubkey, idb)).filter(n => n.startsWith(`haven:${account.pubkey}:`)).map(name => new Promise(resolve => {
    const timer = setTimeout(() => { failed.push(name); resolve() }, waitMs)
    const req = idb.deleteDatabase(name)
    req.onsuccess = () => { clearTimeout(timer); resolve() }
    req.onerror = () => { clearTimeout(timer); failed.push(name); resolve() }
  })))
  return { failed: failed.sort(), revoked }
}
