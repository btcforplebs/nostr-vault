// Opens the Vault's search on words typed somewhere else (the Web of Trust search's "3 in your Vault" line): the words
// wait here until the Vault screen, or the desktop Reader's Vault, takes them. They never go in the address, so they
// stay out of the browser's history.
export const VAULT_FIND = "nv:vault-find"
let waiting = ""

export function openVaultSearch(text, { go = hash => { location.hash = hash }, tell = () => dispatchEvent(new Event(VAULT_FIND)) } = {}) {
  waiting = String(text ?? "").trim()
  if (!waiting) return
  go("#/vault")
  tell()
}
/** Whether words are waiting for the Vault's search. */
export const vaultSearchWaiting = () => waiting !== ""
/** The waiting words, once: "" after that. */
export function takeVaultSearch() { const q = waiting; waiting = ""; return q }

/** "3 in your Vault"; "100+ in your Vault" when there may be more than were counted. */
export const inYourVault = ({ count, more }) => `${count}${more ? "+" : ""} in your Vault`
