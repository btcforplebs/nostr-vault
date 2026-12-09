// Who reacted to a group message (Apple Views/Components/MessageReactorsSheet.swift, #3167): tap a message's reaction
// chips and a sheet lists each emoji with its count, then each person with their face and name ("You" for you).
// Their names are asked for when the sheet opens. The chips themselves are ReactionChips.jsx; a tap on them anywhere in
// the chat is caught here (useReactorTaps), so the chips stay the same component the DMs use.
import { useEffect, useRef } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { EmojiImg } from "./CustomEmoji.jsx"
import { reactionCode } from "../net/custom-emoji.js"
import { fetchProfiles, getProfile } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { useGroupAttachStyles } from "./group-attach-styles.js"

/** The message id a tap or key on its reaction chips names, or "" for anything else. */
export function reactorTarget(el) {
  const chips = el?.closest?.(".msg-reactions")
  return chips?.closest?.("[data-id]")?.dataset?.id ?? ""
}

/** Taps (and Enter / Space) on reaction chips inside `box` open `onOpen(messageId)`. Each draw makes the chips a button
 *  for the keyboard and screen readers. */
export function useReactorTaps(box, onOpen) {
  useEffect(() => {
    for (const c of box.current?.querySelectorAll?.(".msg-reactions:not([data-reactors])") ?? []) {
      c.setAttribute("data-reactors", ""); c.setAttribute("role", "button"); c.tabIndex = 0
      c.setAttribute("aria-label", `${c.getAttribute("aria-label") ?? "Reactions"}. Show who reacted`)
    }
  })
  useEffect(() => {
    const el = box.current
    if (!el) return
    const click = e => { const id = reactorTarget(e.target); if (id) { e.stopPropagation(); onOpen(id) } }
    const key = e => { if ((e.key === "Enter" || e.key === " ") && reactorTarget(e.target)) { e.preventDefault(); onOpen(reactorTarget(e.target)) } }
    el.addEventListener("click", click); el.addEventListener("keydown", key)
    return () => { el.removeEventListener("click", click); el.removeEventListener("keydown", key) }
  }, [box.current, onOpen])
}

/** `chips`: the message's (msg-reactions.js chipsFor). `load(pubkeys)`: may a custom emoji's picture load. */
export function GroupReactorsSheet({ ctx, chips, me, follows, load = () => false, onClose }) {
  useGroupAttachStyles()
  const ref = useRef(null)
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  const people = uniq((chips ?? []).flatMap(c => c.from))
  useEffect(() => {
    const missing = people.filter(pk => pk !== me && !getProfile(pk))
    if (missing.length && ctx.vault) fetchProfiles(ctx.vault, missing, uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {})
  }, [people.join()])
  return (
    <dialog ref={ref} class="mod-dialog group-reactors" aria-label="Who reacted" onClose={onClose}
      onCancel={e => { e.preventDefault(); onClose() }} onClick={e => { e.stopPropagation(); if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <header class="compose-vault-head">
          <h3>Reactions</h3>
          <button type="button" class="small" onClick={onClose}>Done</button>
        </header>
        {!chips?.length && <p class="muted">No reactions now.</p>}
        {(chips ?? []).map(c => {
          const code = reactionCode(c.emoji)
          return (
            <section key={c.emoji} aria-label={`${c.emoji}, ${c.count}`}>
              <div class="group-reactors-emoji">{code && c.url && load(c.from) ? <EmojiImg code={code} url={c.url} /> : c.emoji}<span class="muted">{c.count}</span></div>
              <ul>
                {c.from.map(pk => (
                  <li key={pk}>
                    <Avatar pubkey={pk} size={28} load={pk === me || follows.has(pk)} liveTap={false} />
                    {pk === me ? <span class="author-name">You</span> : <AuthorName pubkey={pk} />}
                  </li>
                ))}
              </ul>
            </section>
          )
        })}
      </div>
    </dialog>
  )
}
