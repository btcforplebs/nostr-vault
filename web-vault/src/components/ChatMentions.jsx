// @ in a DM or group chat's box (Logen 12-03): typing "@" suggests the people in that chat, nobody else, and nothing is
// searched for on the network. A pick puts a readable "@Name" in the box (MentionPicker's tokens); at Send each token
// still in the text becomes nostr:nprofile… . A group message then gets a p tag per person (sendGroupMessage
// `mentions`); a DM never does: in NIP-17 the p tags are who the chat is with, so one more would start a new chat.
import { useCallback, useEffect, useState } from "preact/hooks"
import { nprofileEncode, npubEncode } from "nostr-tools/nip19"
import { Avatar } from "./Avatar.jsx"
import { getProfile, onProfiles } from "../net/profiles.js"
import { mentionAt, rankPeople, resolveMentions, uniqueToken } from "./MentionPicker.jsx"

/** The chat's people matching `query`, best first (MentionPicker's ranker): its members, never you, never someone
 *  blocked. -> up to 8 pubkeys */
export function chatMentionPeople(query, members, { me = "", follows = [], blocked = new Set() } = {}) {
  const pool = [...new Set(members ?? [])].filter(pk => pk && pk !== me && !blocked.has(pk))
  return rankPeople(query, pool, follows, blocked, {})
}

/** The text with each token as nostr:nprofile1… (`hint`: a relay to name in it, e.g. the group's), and whose they
 *  were. -> { content, pubkeys } */
export function chatMentionText(text, tokens, hint = "") {
  const encode = pk => nprofileEncode({ pubkey: pk, relays: hint ? [hint] : [] })
  return resolveMentions(text, tokens, encode)
}

/**
 * The @ state of one chat box. `field`: the textarea's ref; `text` / `setText`: its value. `members`: who may be named.
 * `tokens` / `setTokens`: the names picked so far, kept with the text (useChatDraft.js).
 * -> { strip (the suggestions, or null), keyDown(e) (true when it took the key: ↑/↓ move, Enter or Tab picks,
 *    Escape closes, so Return doesn't also send), track(el) (after input / click), resolve(text), clear() }
 */
export function useChatMentions({ field, text, setText, members, me, follows = [], blocked, hint = "", tokens, setTokens }) {
  const [at, setAt] = useState(null)
  const [active, setActive] = useState(0)
  const [, bump] = useState(0)
  useEffect(() => onProfiles(() => bump(n => n + 1)), [])
  const people = at ? chatMentionPeople(at.query, members, { me, follows, blocked }) : []
  const on = Math.min(active, Math.max(0, people.length - 1))
  useEffect(() => setActive(0), [at?.query])
  const track = useCallback(el => setAt(el ? mentionAt(el.value, el.selectionStart) : null), [])
  const pick = useCallback(pk => {
    const el = field.current, here = el && mentionAt(el.value, el.selectionStart)
    if (!here) return setAt(null)
    const token = uniqueToken(getProfile(pk)?.name, pk, tokens)
    const next = el.value.slice(0, here.start) + token + " " + el.value.slice(here.end)
    const caret = here.start + token.length + 1
    setText(next); setTokens(m => ({ ...m, [token]: pk })); setAt(null)
    requestAnimationFrame(() => { el.focus(); el.setSelectionRange(caret, caret) })
  }, [tokens, setText])
  const keyDown = e => {
    if (!people.length || e.isComposing) return false
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); setActive((on + (e.key === "ArrowDown" ? 1 : people.length - 1)) % people.length); return true }
    if (e.key === "Enter" || e.key === "Tab") { e.preventDefault(); pick(people[on]); return true }
    if (e.key === "Escape") { e.preventDefault(); setAt(null); return true }
    return false
  }
  const strip = people.length ? (
    <div class="mention-picker chat-mentions" id="chat-mentions" role="listbox" aria-label="People in this chat">
      {people.map((pk, i) => {
        const p = getProfile(pk)
        return (
          <button key={pk} type="button" role="option" aria-selected={i === on} class={i === on ? "mention-option on" : "mention-option"}
            onMouseDown={e => { e.preventDefault(); pick(pk) }} onClick={e => { if (e.detail === 0) pick(pk) }}>
            {/* A stranger's picture waits, as everywhere in Messages. */}
            <Avatar pubkey={pk} size={28} load={follows.includes(pk)} />
            <span class="mention-option-text"><span class="mention-option-name">{p?.name || npubEncode(pk).slice(0, 12) + "…"}</span></span>
          </button>
        )
      })}
    </div>
  ) : null
  return {
    strip, keyDown, track, open: !!at && people.length > 0,
    resolve: t => chatMentionText(t ?? text, tokens, hint),
    clear: () => { setTokens({}); setAt(null) },
  }
}
