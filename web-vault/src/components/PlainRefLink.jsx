// A post's code written without "nostr:" (nevent, note, naddr), anywhere text is drawn: a short link in the running text,
// like nevent1qq…x4f2, never a frame. Drawing it fetches nothing; a tap opens the post. In a message (`dm`) the first tap
// asks your own relays and only a second one the author's, as a card's does (MessageCard.jsx): whoever sent it picked them.
import { useEffect, useRef, useState } from "preact/hooks"
import { lazyScreen } from "../screens/lazy.jsx"
import { showToast } from "./Toast.jsx"
import { THREAD_KINDS, openPlan, openRef } from "./open-ref.js"
import { hiddenText } from "./HiddenPost.jsx"
import { getBlocks, hiddenWhy } from "../net/blocks.js"
import { GROUP_KINDS, canonicalId, parseGroupRef } from "../net/group-ref.js"
import { groupPageHash } from "../net/group-link.js"
import { groupRefOptions } from "../net/groups.js"
import { messageRef } from "../net/message-refs.js"
import { shortCode } from "../net/plain-post.js"
import { loadRef, loadRefFromAuthor, localRef, refAuthor } from "../net/message-ref-load.js"
import { rememberNoteRef } from "../net/note-lookup.js"
import { fetchQuote, quoteSource } from "../net/quotes.js"

const Sheet = lazyScreen("MessageRefSheet", () => import("./MessageRefSheet.jsx"), { fallback: () => null, failed: () => null })
const say = message => showToast({ key: "plain-ref", icon: "warn", message })

export const PLAIN_REF_TEXT = { missing: "Couldn't find that post", again: "Not on your relays. Tap again to look on the author's relays", deleted: "This post was deleted", offline: "You're offline" }

/** `token`: the code as written. One that doesn't read stays as text. */
export function PlainRefLink({ token, dm = false }) {
  const [busy, setBusy] = useState(false)
  const [sheet, setSheet] = useState(null)
  const askAuthor = useRef(false), alive = useRef(true)
  useEffect(() => () => { alive.current = false }, [])
  const r = messageRef(token)
  if (!r) return <span>{token}</span>
  const { q } = r, label = shortCode(r.ref)
  if (r.kind === GROUP_KINDS.metadata) {
    const g = parseGroupRef(r.ref, groupRefOptions())
    return g.ref ? <a class="mention group-link" href={groupPageHash(g.ref, "")} onClick={e => e.stopPropagation()}>Group {canonicalId(g.ref)}</a> : <span class="mention">{label}</span>
  }
  // A post: its thread finds it, with the code's own hints, as a framed one would.
  if (!dm && q.type === "note" && (r.kind == null || THREAD_KINDS.has(r.kind))) {
    return <a class="nostr-link" href={`#/thread/${q.id}`} onClick={e => { e.stopPropagation(); rememberNoteRef(q.id, { relays: q.relays, author: q.author ?? null }) }}>{label}</a>
  }
  const find = async () => {
    if (!dm) return { ev: await fetchQuote(q, { ...quoteSource(), save: false }) }
    const here = await localRef(q).catch(() => null)
    if (here) return here
    return askAuthor.current ? loadRefFromAuthor(q) : loadRef(q)
  }
  const open = async e => {
    e.stopPropagation()
    if (busy) return
    if (globalThis.navigator?.onLine === false && !(await localRef(q).catch(() => null))) return say(PLAIN_REF_TEXT.offline)
    setBusy(true)
    const got = await find().catch(() => null)
    if (!alive.current) return
    setBusy(false)
    if (got?.deleted) return say(PLAIN_REF_TEXT.deleted)
    if (!got?.ev) {
      const next = dm && got?.missing && !askAuthor.current && !!refAuthor(q)
      askAuthor.current = next
      return say(next ? PLAIN_REF_TEXT.again : PLAIN_REF_TEXT.missing)
    }
    // A thread says itself what is muted in it, with Show; anything else says so here and stays shut.
    const why = hiddenWhy(got.ev, getBlocks().blocked)
    if (why && (why === "blocked" || openPlan(got.ev) !== "thread")) return say(hiddenText(why))
    if (openRef(got.ev) === "sheet") setSheet(got.ev)
  }
  return <>
    <button type="button" class="nostr-link" aria-busy={busy || undefined} onClick={open}>{label}</button>
    {sheet && <Sheet event={sheet} onClose={() => setSheet(null)} />}
  </>
}
