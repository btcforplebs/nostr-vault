// A note hidden ONLY by a muted word is offered back with Show (Logen 2026-12-13: "I need an unhide if it's just a
// muted word. If it's a muted person, it stays muted or hidden"). The feed keeps such a note as a slim "Hidden: muted
// word" row; a note a blocked person wrote (or reposted, or a reply to one), or one a muted thread or hashtag hides,
// stays out entirely, even when it also holds a muted word. A note shown with Show stays shown until the page reloads.
// iPhone/Mac and Android show the same row and words. In a thread, muted-thread.js makes one row of them.
import { judgeNote, VERDICTS } from "./web-gate.js"
import { isBlockedNote, muteSet } from "./blocks.js"

// The gate's web (web-gate.js gateWeb) or the block list (blocks.js muteSet) with its muted words taken out, built once.
const wordless = new WeakMap()
const once = (key, make) => { if (!wordless.has(key)) wordless.set(key, make()); return wordless.get(key) }
const webWithoutWords = web => once(web, () => ({ ...web, words: [] }))
const wordlessSet = blocked => once(blocked, () => Object.assign(muteSet([...blocked]), { words: [], hashtags: blocked.hashtags ?? new Set(), threads: blocked.threads ?? new Set() }))

/** The block list with its muted words taken out: what still hides a post once Show was used. */
export const blockedWithoutWords = blocked => (blocked?.words?.length ? wordlessSet(blocked) : blocked)

/** The feed gate's verdict for a note the gate blocked: the verdict it gets with no muted words when a muted word is
 *  all that blocked it, else "blocked". */
export function verdictWithoutWords(ev, web, opts = {}) {
  if (!web?.words?.length) return VERDICTS.blocked
  return judgeNote(ev, webWithoutWords(web), opts)
}

/** True when the block list hides `ev` and would not without its muted words. `authorOf(id)`: a parent's author. */
export function hiddenOnlyByWord(ev, blocked, authorOf = () => null) {
  if (!ev || !blocked?.words?.length) return false
  return isBlockedNote(ev, blocked, authorOf) && !isBlockedNote(ev, blockedWithoutWords(blocked), authorOf)
}

// Ids shown with Show this page load, and who to tell.
const shown = new Set()
const listeners = new Set()
export const wasShown = id => shown.has(id)
export function showWordHidden(id) {
  if (!id || shown.has(id)) return
  shown.add(id)
  for (const f of listeners) f(id)
}
export const onWordShown = f => { listeners.add(f); return () => listeners.delete(f) }
export const forgetWordShown = () => shown.clear() // tests
