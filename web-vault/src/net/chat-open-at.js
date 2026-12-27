// A search result opens its chat at the message found, not at the newest: the tap leaves the message's id here and the
// chat takes it once that message is in it (components/chat-pages.js). In memory only.
let wanted = null
const listeners = new Set()
export function onChatOpenAt(cb) { listeners.add(cb); return () => listeners.delete(cb) }
/** `key`: the conversation's peer, or the group's key. No `id`: the chat opens at its newest message. */
export function openChatAt(key, id = "") {
  wanted = id ? { key, id } : null
  if (wanted) for (const cb of listeners) cb()
}
/** The message chat `key` was asked to open at, once; "" while `has(id)` is false. Opening another chat forgets it. */
export function takeChatOpenAt(key, has = () => true) {
  if (!wanted) return ""
  if (wanted.key !== key || !has(wanted.id)) return ""
  const { id } = wanted
  wanted = null
  return id
}
