// What's half-written in each private conversation and group chat: the words, who they name, the photos and videos in
// the tray, and the message being answered. It lives here and not in the screen, so going back to Messages, opening
// another chat or resizing the window doesn't throw it away (web bug hunt 2026-12-22, #17), and a group send that ends
// after its chat was left still has somewhere to say so (#16). In memory only; dm-unsent.js keeps the private
// conversations' words encrypted, for a page the phone closes.

const EMPTY = Object.freeze({ text: "", tokens: {}, items: [], replying: null, uploading: null, waiting: 0, status: "" })
const drafts = new Map() // key -> draft
const listeners = new Set()

/** The key of one account's chat. `kind`: "dm" (id: the peer) or "group" (id: its key). */
export const chatDraftKey = (me, kind, id) => `${me} ${kind} ${id}`
export const chatDraft = key => drafts.get(key) ?? EMPTY

/** Changes `key`'s draft: the fields to set, or a function of the draft giving them. */
export function putChatDraft(key, change) {
  const cur = chatDraft(key), next = { ...cur, ...(typeof change === "function" ? change(cur) : change) }
  const kept = next.text || next.items.length || next.replying || next.uploading || next.waiting || next.status
  if (kept) drafts.set(key, next); else drafts.delete(key)
  for (const f of [...listeners]) f(key)
}
/** `f(key)` on every change. -> stop */
export function onChatDrafts(f) { listeners.add(f); return () => listeners.delete(f) }

/** A refused message put back in its box: ahead of whatever was typed since, never over it (#15). */
export const givenBack = (draft, { text, replying = null }) => ({
  text: draft.text.trim() ? `${text}\n${draft.text}` : text,
  replying: draft.replying ?? replying,
})

/** The names still in the box: the ones a sent message used go with it. */
export const tokensIn = (tokens, text) => Object.fromEntries(Object.entries(tokens).filter(([t]) => text.includes(t)))

/** Frees the tray's small pictures once their items are gone. */
export const freePreviews = items => items.forEach(i => i.preview?.startsWith("blob:") && URL.revokeObjectURL(i.preview))

/** The accounts with a message on its way from a chat box: uploading, or waiting for the signer. */
export const sendingFrom = () => [...drafts].filter(([, d]) => d.uploading || d.waiting).map(([key]) => key.split(" ")[0])
