// WoT search leaves out notes written by any account signed in on this browser (Logen 12-03, Tod 1c0b4799): your own
// notes live in the Vault's search now (VaultSearch.jsx), so the global search on the WoT page shows everyone else's.
// Only notes: your accounts' profiles still show under Users.

/** `notes` without the ones whose author is in `own` (a Set or array of hex pubkeys). */
export function withoutOwnNotes(notes, own) {
  const mine = own instanceof Set ? own : new Set(own)
  return mine.size ? notes.filter(ev => !mine.has(ev.pubkey)) : notes
}
