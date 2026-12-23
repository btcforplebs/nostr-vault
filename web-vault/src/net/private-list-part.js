// The encrypted part of a list an account keeps for itself (NIP-51: a JSON array of tags in the content). A signer can
// answer with nothing, an error text or the text it was given, so its answer is checked both ways: a part that couldn't
// be opened or sealed is never written over. The apps' rules (Android PrivateListPart.kt, iPhone BookmarkList.swift).
import { isNip04 } from "./blocks.js"

/** `plaintext` as tags; null when it isn't a JSON array of string arrays. Nothing at all is null too, not "no
 *  entries" (that is "[]"): taking a signer's empty answer for an empty list would write over every private entry. */
export function partTags(plaintext) {
  let a
  try { a = JSON.parse(plaintext) } catch { return null }
  return Array.isArray(a) && a.every(t => Array.isArray(t) && t.every(v => typeof v === "string")) ? a : null
}

/** `content`'s tags: none when it is empty, null when it can't be opened. `decrypt(ciphertext, nip04)`. */
export async function openPart(content, decrypt) {
  const c = String(content ?? "").trim()
  if (!c) return []
  try { return partTags(await decrypt(c, isNip04(c))) } catch { return null }
}

/** `tags` encrypted, or null when the answer can't be published: it isn't in the scheme asked for, it can be read as
 *  it is, or it doesn't open again to exactly what went in. */
export async function sealPart(tags, nip04, { decrypt, encrypt }) {
  const plain = JSON.stringify(tags)
  try {
    const sealed = await encrypt(plain, nip04)
    if (typeof sealed !== "string" || !sealed.trim() || isNip04(sealed) !== nip04 || partTags(sealed)) return null
    return (await decrypt(sealed, nip04)) === plain ? sealed : null
  } catch { return null }
}
