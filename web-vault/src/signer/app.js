// Signing in with a key kept on this computer by the Linux app (session method "app"). The page never has the key: it
// asks the app (app-channel.js), which checks each request and asks the person in its own window when it needs a yes.
import { checkedPubkey, loadAccounts, loadSession, saveSession } from "../session.js"
import { assertNoSecretKey } from "../net/secret-key-leak.js"
import { appError, appHello, askApp, askAppScreen } from "./app-channel.js"
import { wellFormed } from "./local.js"

const now = () => Math.floor(Date.now() / 1000)
/** How far ahead the app lets a list be dated (haven-go/cmd/nv-signer README, "Always refused"). */
const AHEAD_S = 600
const isList = kind => kind === 0 || kind === 3 || (kind >= 10000 && kind < 20000) || (kind >= 30000 && kind < 40000)

const day = at => new Date(at * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })
/** Why a list, the profile or app data wasn't saved: the newest copy is dated ahead, and a new one has to come after it. */
export const datedAhead = at => `Not saved: the version you have now is dated ahead, ${day(at)}, so a newer one can't be saved until then. Another app or a wrong clock dated it that way. Nothing was changed.`

/** The events a deletion names by id, whole, as the app wants them. Any other shape is left out: one bad entry would
 *  have the app refuse the lot. The app asks the person about an id with no event. */
export function wholeEvents(events, tags) {
  const named = new Set((tags ?? []).filter(t => t[0] === "e").map(t => t[1]))
  return (events ?? []).filter(ev => named.has(ev?.id) && Number.isInteger(ev.kind) && Number.isInteger(ev.created_at) && typeof ev.content === "string" &&
    Array.isArray(ev.tags) && ev.tags.every(t => Array.isArray(t) && t.every(x => typeof x === "string")))
    .map(({ kind, created_at, tags, content }) => ({ kind, created_at, tags, content }))
}

export function appSigner(pubkey) {
  const closed = new AbortController()
  const crypt = (op, scheme) => async (peer, text) => {
    const answer = await askApp(op, { pubkey, scheme, peer, text }, [closed.signal])
    if (typeof answer.text !== "string") throw appError("internal")
    return answer.text
  }
  return {
    method: "app",
    crypto: { encrypt: crypt("encrypt", "nip44"), decrypt: crypt("decrypt", "nip44"), encrypt04: crypt("encrypt", "nip04"), decrypt04: crypt("decrypt", "nip04") },
    /** `deleted`: for a kind 5, the events it deletes, so the app can see what they are instead of asking about each. */
    signEvent: async (template, { signal, deleted } = {}) => {
      assertNoSecretKey(template, pubkey)
      const { kind, created_at, tags, content } = template
      const event = { kind, created_at, tags, content }
      try {
        return (await askApp("sign", { pubkey, event, ...(kind === 5 ? { deleted: wholeEvents(deleted, tags) } : {}) }, [closed.signal, signal].filter(Boolean))).event
      } catch (e) {
        if (e?.appCode === "wrong_date" && isList(kind) && created_at > now() + AHEAD_S) throw appError("wrong_date", datedAhead(created_at))
        throw e
      }
    },
    close: () => closed.abort(),
  }
}

/** A step's answer, or null when the person cancelled it: nothing changed, and there is nothing to say. */
const orNull = asked => asked.catch(e => { if (e?.appCode === "cancelled" || e?.appCode === "declined") return null; throw e })

export const withAppKey = pubkey => ({ signer: appSigner(pubkey), session: { method: "app", pubkey } })

/** "Keep a key on this computer": the app's window makes one or brings one in. -> { signer, session }, or null. */
export async function appSignIn() {
  const answer = await orNull(askAppScreen("add"))
  return answer && withAppKey(checkedPubkey(answer.pubkey))
}

/** Before an account that signs with the app is used: the app must be there, with its key. */
export async function checkAppAccount({ pubkey }, hello = appHello) {
  const app = await hello()
  if (!app) throw appError("no_answer", "The app didn't answer, so nothing changed. Quit Nostr Vault and open it again.")
  if (!app.keys.includes(pubkey)) throw appError("no_key")
}

/** The app's keys this page has no way to sign with yet (a key made while setting the app up, say). */
export function unusedKeys(keys, accounts = loadAccounts()) {
  const signs = new Set(accounts.filter(a => a.method !== "readonly").map(a => a.pubkey))
  return (keys ?? []).filter(k => !signs.has(k))
}

/** The app's Back up your key. -> true once shown, false when cancelled. */
export const backUpKey = async pubkey => !!(await orNull(askAppScreen("backup", { pubkey })))

/**
 * An older account whose locked key is in this browser (method "local") moves into the app: the app gets the locked key,
 * asks for its password, and answers once the key is saved, read back and open. Only then does the account sign with
 * the app, which drops the locked key and its sealed copy from this browser. -> true, or false when cancelled. On
 * anything but true nothing here has changed.
 */
export async function moveKeyToApp(session, storage = localStorage) {
  if (!wellFormed(session?.ncryptsec)) throw appError("bad_request", "The locked key kept here is damaged, so it wasn't moved.")
  const answer = await orNull(askAppScreen("move", { pubkey: session.pubkey, ncryptsec: session.ncryptsec }))
  if (!answer) return false
  if (answer.pubkey !== session.pubkey) throw appError("internal", "The app answered for another account, so the key here was left as it was.")
  const current = loadSession(storage)
  if (current?.pubkey !== session.pubkey || current.method !== "local" || current.ncryptsec !== session.ncryptsec)
    throw appError("internal", "This account changed in another window, so the key here was left as it was. Reload the page and try again.")
  saveSession({ method: "app", pubkey: session.pubkey }, storage)
  return true
}
