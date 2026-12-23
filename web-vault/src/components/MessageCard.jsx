// A post, article, stream, song or list linked in a message (net/message-refs.js), as a small card. It has one height
// from the first frame, whatever it says. Drawing it asks no relay, no profile and no picture host: it fills in only
// when this browser already has the post. Otherwise "Tap to load" asks your own relays, and "Look on the author's
// relays" is a second tap of its own (net/message-ref-load.js). The words are the same in every app.
import { lazyScreen } from "../screens/lazy.jsx"
import { useEffect, useRef, useState } from "preact/hooks"
import { useProfile } from "./useProfile.js"
import { useBlocked } from "./QuotedNote.jsx"
import { hiddenText } from "./HiddenPost.jsx"
import { openPlan, openRef, playItem } from "./open-ref.js"
import { current } from "../readers/player.js"
import { PlayGlyph, usePlaying } from "./MessageAudio.jsx"
import { getBlocks, hiddenWhy } from "../net/blocks.js"
import { clean } from "../net/clean-mode.js"
import { messageLine } from "../net/message-line.js"
import { refLabel } from "../net/message-refs.js"
import { heldRef, loadRef, loadRefFromAuthor, localRef, refAuthor } from "../net/message-ref-load.js"
import { onQuotes, quoteKey, quoteSource } from "../net/quotes.js"
import { onActionState } from "../net/actions.js"
if (import.meta.env) import("../styles/message-card.css")

const Sheet = lazyScreen("MessageRefSheet", () => import("./MessageRefSheet.jsx"), { fallback: () => null, failed: () => null })

export const CARD_TEXT = { tap: "Tap to load", loading: "Loading…", missing: "Not on your relays", author: "Look on the author's relays",
  nowhere: "Not on the author's relays", deleted: "This post was deleted" }

const PLAYS = new Set([36787, 31337, 30054]) // a song or a podcast episode, by its link

/** A post's line on its card: its title or name, else its first words, links in words. */
export function refText(ev) {
  const tag = n => ev.tags?.find(t => t[0] === n && String(t[1] ?? "").trim())?.[1]
  const s = tag("title") ?? tag("name") ?? ev.content
  return clean(messageLine(String(s ?? "").slice(0, 600))) || "No text"
}

export function MessageCard({ r }) {
  const { q } = r, key = quoteKey(q)
  const [got, setGot] = useState(() => heldRef(q)) // { ev } | { deleted } | null
  const [step, setStep] = useState("tap") // "tap" | "loading" | "missing" | "author" (being asked) | "nowhere"
  const [sheet, setSheet] = useState(false)
  const alive = useRef(true)
  useEffect(() => () => { alive.current = false }, [])
  // This browser's own copy, now and again once the vault is up or a post is deleted. No relay.
  useEffect(() => {
    let live = true, vault = quoteSource()?.vault
    const look = () => localRef(q).then(g => { if (live && g) setGot(g) }).catch(() => {})
    look()
    const a = onQuotes(() => { const v = quoteSource()?.vault; if (v !== vault) { vault = v; look() } })
    const b = onActionState(id => { if (id === got?.ev?.id) look() })
    return () => { live = false; a(); b() }
  }, [key, got?.ev?.id])
  const ev = got?.ev ?? null
  const blocked = useBlocked()
  const why = ev ? hiddenWhy(ev, blocked) : null
  const author = useProfile(ev?.pubkey ?? refAuthor(q) ?? "")?.name // in memory only
  // `back`: the step this one started from, shown again when no relay answered.
  const run = async (busy, ask, miss, back) => {
    if (step === "loading" || step === "author") return
    if (globalThis.navigator?.onLine === false) return // still "Tap to load"
    setStep(busy)
    const g = await ask(q).catch(() => null)
    if (!alive.current) return
    if (g && !g.missing) setGot(g)
    setStep(g ? (g.missing ? miss : "tap") : back)
    return g
  }
  // Play on one that isn't here yet: loaded, then played, unless something else was started meanwhile.
  const loadAndPlay = async () => {
    const before = current()?.id, g = await run("loading", loadRef, "missing", "tap")
    const found = (g?.ev || g?.deleted ? g : await localRef(q).catch(() => null))?.ev // no relay has it: the vault may, however late
    if (found && alive.current && current()?.id === before && !hiddenWhy(found, getBlocks().blocked) && openPlan(found) === "song") openRef(found)
  }
  const plan = ev && !why ? openPlan(ev) : ""
  const playing = usePlaying(plan === "song" ? playItem(ev).id : "")
  const plays = plan === "song" || (!got && PLAYS.has(r.kind) && (step === "tap" || step === "loading"))
  const label = refLabel(ev && !why && r.kind == null ? { kind: ev.kind } : r)
  const text = got?.deleted ? CARD_TEXT.deleted : why ? hiddenText(why, { quote: true }) : ev ? refText(ev)
    : step === "author" ? CARD_TEXT.loading : CARD_TEXT[step]
  const open = () => { if (openRef(ev) === "sheet") setSheet(true) }
  const act = got?.deleted || why ? null : ev ? (plan === "ended" ? null : open) : step === "tap" ? PLAYS.has(r.kind) ? loadAndPlay : () => run("loading", loadRef, "missing", "tap") : null
  const tap = fn => e => { e.stopPropagation(); fn() }
  const body = <>
    {plays && <PlayGlyph playing={playing.playing} />}
    <span class="msg-card-label">{label}{plan === "ended" ? " · Ended" : ""}{author && !why ? ` · ${clean(author)}` : ""}</span>
    <span class={`msg-card-text${ev && !why ? "" : " quiet"}`} role={act && !ev ? undefined : "status"}>{playing.error || text}</span>
  </>
  return (
    <span class="msg-card">
      {act ? <button type="button" class={`msg-card-main${plays ? " plays" : ""}`} onClick={tap(act)} aria-pressed={plan === "song" ? playing.playing : undefined}>{body}</button> : <span class="msg-card-main">{body}</span>}
      {!got && step === "missing" && refAuthor(q) && <button type="button" class="msg-card-more" onClick={tap(() => run("author", loadRefFromAuthor, "nowhere", "missing"))}>{CARD_TEXT.author}</button>}
      {sheet && <Sheet event={ev} onClose={() => setSheet(false)} />}
    </span>
  )
}
