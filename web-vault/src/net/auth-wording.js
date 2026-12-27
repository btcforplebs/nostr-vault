// How a relay says "sign in first". NIP-01's reason starts with "auth-required:", but some relays put a word of their
// own before it (relay.nostr.net: "ERROR: auth-required: ..."). A relay's words only ever lead to a sign-in where the
// caller would sign in anyway: on the account's own relays (relay-auth.js, dm-read-auth.js).
const OWN_WORD = /^\W*(?:error|notice|closed)\b\W*/i

/** The reason without a relay's own word before it: "ERROR: auth-required: x" -> "auth-required: x". */
export const plainReason = reason => {
  const why = String(reason ?? "").trim(), rest = why.replace(OWN_WORD, "")
  return /^(?:auth-required|restricted)\b/i.test(rest) ? rest : why
}
/** Whether a CLOSED, or a refused EVENT, asks for a sign-in. */
export const asksSignIn = reason => /^auth-required\b/i.test(plainReason(reason))
