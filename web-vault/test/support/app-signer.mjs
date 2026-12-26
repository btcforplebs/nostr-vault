// A stand-in for the Linux app's window, answering as src/signer/APP_SIGNER.md says. Keys are made by the tests.
// `made` (pubkey -> when, in seconds) are the keys it made itself; one is left out once it has signed a profile, a
// follow list or a relay list for it.
// `files` and `keyring` are what the app keeps on disk: a test compares them before and after.
import { finalizeEvent, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import * as nip04 from "nostr-tools/nip04"
import { decrypt as openLocked } from "nostr-tools/nip49"
import { setAppChannel } from "../../src/signer/app-channel.js"

const no = code => Object.assign(new Error(code), { code })

/** `says`: { [op]: (request, app) => answer | throws no(code) } takes the place of what the app would do. */
export function standInApp({ keys = [], says = {}, ...waits } = {}) {
  const target = new EventTarget(), asked = [], agreed = new Map()
  const app = { asked, target, files: new Map(), keyring: new Map(), made: new Map(), says, no, ops: () => asked.map(q => q.op), put: sk => { const pk = getPublicKey(sk); app.files.set(pk, sk); app.keyring.set(pk, "password"); return pk } }
  for (const sk of keys) app.put(sk)
  const keyOf = pk => { if (!app.files.has(pk)) throw no("no_key"); return app.files.get(pk) }
  const does = {
    hello: () => ({ keys: [...app.files.keys()], made: [...app.made].map(([pubkey, at]) => ({ pubkey, at })) }),
    sign: q => { const event = finalizeEvent({ ...q.event }, keyOf(q.pubkey)); if ([0, 3, 10002].includes(event.kind)) app.made.delete(q.pubkey); return { event } },
    encrypt: q => crypt(q, "encrypt"), decrypt: q => crypt(q, "decrypt"),
    add: () => { throw no("cancelled") },
    move: q => { const sk = openLocked(q.ncryptsec, app.password); if (getPublicKey(sk) !== q.pubkey) throw no("bad_request"); return { pubkey: app.put(sk) } },
    backup: q => { keyOf(q.pubkey); return {} },
    signout: q => { const token = `yes-${agreed.size}`; agreed.set(token, q.pubkeys); return { token } },
    delete: q => { if (!agreed.get(q.token)?.includes(q.pubkey)) throw no("declined"); app.files.delete(q.pubkey); app.keyring.delete(q.pubkey); return {} },
  }
  const crypt = async (q, way) => {
    const sk = keyOf(q.pubkey)
    return { text: q.scheme === "nip04" ? await nip04[way](sk, q.peer, q.text) : nip44[way](q.text, nip44.getConversationKey(sk, q.peer)) }
  }
  const listen = async e => {
    if (typeof e.detail !== "string") throw new Error("the page sent something other than a string")
    const q = JSON.parse(e.detail)
    asked.push(q)
    if (q.op === "stop") return
    let answer
    try { answer = { ok: true, ...(await (says[q.op] ?? does[q.op])(q, app)) } } catch (err) { answer = { error: { code: err.code ?? "internal" } } }
    target.dispatchEvent(new CustomEvent("nv-signer-answer", { detail: JSON.stringify({ v: 1, id: q.id, ...answer }) }))
  }
  target.addEventListener("nv-signer-ask", listen)
  setAppChannel({ here: () => true, target: () => target, helloMs: 100, ...waits })
  app.does = does
  app.leave = () => setAppChannel(null)
  return app
}
