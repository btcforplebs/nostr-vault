// A key kept in this browser (method "local"): the web app no longer makes one or signs in with one (Logen 2026-12-20,
// "remove it": a secret key, even password-locked, does not belong in a web page). An account that was made here, or
// signed in with an ncryptsec, before then still has { ncryptsec, skSealed } in this browser's storage. It never signs
// again: main.jsx shows it one screen (screens/LocalKeyExit.jsx) to copy its locked key (the ncryptsec, never a plain
// nsec) and sign out, which deletes both copies from this browser. Nothing here opens, unseals or logs the key.
import { bech32 } from "@scure/base"

/** Whether a session is a key kept in this browser, which only gets the copy-and-sign-out screen now. */
export const isLocalKey = session => session?.method === "local"

/** Where the copied ncryptsec works, now that this web app takes none. */
export const SAVED_KEY_USE = "It opens with the password you chose, in the Nostr Vault app or a Nostr signer app that takes an ncryptsec (NIP-49)."

/** Said instead of the key when the stored ncryptsec is missing or isn't one NIP-49 can open. */
export const DAMAGED = "The locked key kept in this browser is missing or damaged, so there is nothing here to copy. Signing out deletes what is left of it."

/** Whether `ncryptsec` is a NIP-49 key: bech32 "ncryptsec", version 2, a scrypt cost of 1 to 20 and a 48-byte sealed
 *  key. No password is tried. */
export function wellFormed(ncryptsec) {
  if (typeof ncryptsec !== "string") return false
  try {
    const { prefix, words } = bech32.decode(ncryptsec, 5000)
    const b = bech32.fromWords(words)
    return prefix === "ncryptsec" && b.length === 91 && b[0] === 2 && b[1] >= 1 && b[1] <= 20
  } catch { return false }
}
