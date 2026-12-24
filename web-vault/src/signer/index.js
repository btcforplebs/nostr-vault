import { extensionSigner } from "./nip07.js"
import { bunkerSigner } from "./nip46.js"
import { readonlySigner } from "./readonly.js"
import { appSigner } from "./app.js"

export function signerFor(session, pool) {
  if (session.method === "nip07") return extensionSigner(session.pubkey)
  if (session.method === "nip46") return bunkerSigner(session, pool)
  if (session.method === "app") return appSigner(session.pubkey)
  if (session.method === "readonly") return readonlySigner()
  // A key kept in this browser never signs again (signer/local.js): main.jsx shows it the copy-and-sign-out screen
  // and never starts the app, so it gets a signer that can't sign.
  if (session.method === "local") return readonlySigner()
  throw new Error(`unknown sign-in method ${session.method}`)
}
