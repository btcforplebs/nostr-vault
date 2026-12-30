// A post's code written without "nostr:" (nevent, note, naddr): a link in the text, never a frame. Only what the code
// looks like; no relay and no app state, so the public post page reads articles with it too.
import { decode } from "nostr-tools/nip19"

/** A code on its own: not part of a word, a path or an address (npub1…@host, npub1….host). A pattern's source, with no
 *  capture group. */
export const bareCode = names => String.raw`(?<![A-Za-z0-9_/:.=?&#%+~@-])@?(?:${names})1[02-9ac-hj-np-z]{20,}(?![A-Za-z0-9_@]|\.[A-Za-z0-9])`
export const PLAIN_POST = bareCode("note|nevent|naddr")

/** Whether a token is a post's code with no "nostr:". */
export const isPlainPost = token => /^@?(?:note|nevent|naddr)1[02-9ac-hj-np-z]+$/i.test(token)
/** The code in such a token, lower case, or "" when it doesn't read. */
export function plainCode(token) {
  const code = String(token).replace(/^@/, "").toLowerCase()
  try { decode(code); return code } catch { return "" }
}
/** A code short enough for running text: nevent1qq…x4f2. */
export const shortCode = ref => `${ref.slice(0, 9)}…${ref.slice(-4)}`
