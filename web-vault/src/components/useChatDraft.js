// One chat's half-written message (net/chat-drafts.js) for the screen that shows it.
import { useLayoutEffect, useState } from "preact/hooks"
import { chatDraft, onChatDrafts, putChatDraft } from "../net/chat-drafts.js"

const applied = (next, cur) => (typeof next === "function" ? next(cur) : next)

/** -> the draft's fields, with put(change), setText, setTokens, setReplying. The setters work after the screen is gone. */
export function useChatDraft(key) {
  const [, bump] = useState(0)
  useLayoutEffect(() => onChatDrafts(k => { if (k === key) bump(n => n + 1) }), [key])
  const put = change => putChatDraft(key, change)
  return {
    ...chatDraft(key), put,
    setText: t => put(d => ({ text: applied(t, d.text) })),
    setTokens: t => put(d => ({ tokens: applied(t, d.tokens) })),
    setReplying: r => put(d => ({ replying: applied(r, d.replying) })),
  }
}
