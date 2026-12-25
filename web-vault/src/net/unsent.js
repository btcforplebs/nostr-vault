// Messages that haven't gone out yet live in this page's memory only, so closing it, reloading it or switching account
// loses them. This asks first (web bug hunt 2026-12-22, #11). What counts as unsent is told by chat-unsent.js, which
// loads with the chat screens; until then there is nothing to lose and nothing here runs.
import { loadSession } from "../session.js"

const sources = new Set()
const waiting = () => {
  if (!sources.size) return false
  const me = loadSession()?.pubkey // signed out, or already switched: the leaving was agreed to
  return !!me && [...sources].some(f => f().includes(me))
}
const onUnload = e => { if (waiting()) { e.preventDefault(); e.returnValue = "" } }

/** `owners()` -> the accounts with something unsent. The browser's own "Leave site?" is asked while there is any. */
export function watchUnsent(owners, win = globalThis) {
  if (!sources.size) win.addEventListener?.("beforeunload", onUnload)
  sources.add(owners)
}

export const NOT_SWITCHED = "Not switched. Your unsent message is still in Messages."
/** Before a switch: throws NOT_SWITCHED when something is unsent and they choose to stay. */
export function askBeforeSwitch(ask = q => globalThis.confirm?.(q) ?? true) {
  if (waiting() && !ask("A message hasn't been sent yet. If you switch accounts now, it's lost. Switch anyway?")) throw new Error(NOT_SWITCHED)
}
