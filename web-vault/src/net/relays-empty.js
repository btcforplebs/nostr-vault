// The Relays feed's empty-state wording and the picker-open event (components/RelaysEmpty.jsx). Pure, for tests.
export const RELAYS_PICK_EVENT = "nv-relays-pick"
export const openRelayPicker = (win = globalThis) => win.dispatchEvent?.(new Event(RELAYS_PICK_EVENT))

/** Title + line for the state. `picked`: relays are chosen; `everyone`: the feed isn't held to the web of trust. Pure. */
export function relaysEmptyText({ picked, everyone = false }) {
  if (!picked) return { title: "Pick relays to read", line: "This feed shows posts from only the relays you pick, and a post from here goes only to them." }
  return { title: "No posts from these relays yet", line: everyone ? "Nothing came back from them." : "Nothing from people in your web of trust came back from them." }
}
