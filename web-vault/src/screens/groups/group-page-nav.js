// Going between a group's page and its chat, which are two addresses (net/group-page.js). Each note here is left by the
// tap and taken once by the screen it opens, so it can't go stale.
import { groupAboutHash } from "../../net/group-page.js"
import { groupKey } from "../../net/group-ref.js"

let behind = null, joinVoice = null

/** The chat's own way to its page: Open chat there goes back to this chat instead of adding another. */
export function openPageFromChat(ref, win = globalThis) { behind = groupKey(ref); win.location.hash = groupAboutHash(ref) }
/** Whether the page was opened from its chat, which is then the entry behind it. */
export function takeChatBehind(key) { const yes = behind === key; behind = null; return yes }

/** Join on the page's voice card: the chat it opens joins the room at once. */
export function askVoiceJoin(key) { joinVoice = key }
export function takeVoiceJoin(key) { const yes = !!key && joinVoice === key; joinVoice = null; return yes }
