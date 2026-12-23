import { OUTSIDE_TEXT, useOutside } from "./outside-web.js"
import { memoCard } from "./memo-card.js"
import { useEffect, useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { Mention, NoteText } from "./NoteText.jsx"
import { useBlocked, useQuote } from "./QuotedNote.jsx"
import { hiddenWhy, repostState } from "../net/blocks.js"
import { repostHiddenText } from "./HiddenPost.jsx"
import { useProfile } from "./useProfile.js"
import { ago } from "./time.js"
import { ZapButton } from "./ZapButton.jsx"
import { MoreMenu } from "./Moderation.jsx"
import { READ_ONLY_SHORT } from "../signer/readonly.js"
import { repostWithUndo } from "./repost-undo.js"
import { act, actionContext, actionState, actionTarget, compose, gateIds, isDeleted, loadSent, onActionState } from "../net/actions.js"
import { rememberNote } from "../desktop/noteIndex.js"
import { replyToPubkey, repostInner, repostedId, threadRefs } from "../net/thread.js"
import { parentHintRelays, parentRefs } from "../net/parent-hints.js"
import { Badges } from "./Badges.jsx"
import { ParentPreview, parentQuote } from "./ParentPreview.jsx"
import { KindBody, hasKindBody } from "./FeedKinds.jsx"
import { SnoBody } from "./SnoObject.jsx"
import { SNO_KIND } from "../readers/sno.js"
import { GENERIC_REPOST_KIND, SHOWN_REPOST_KINDS, commentParentAuthor, genericRepostInner, repostRef } from "../net/feed-kinds.js"
import { TranslateButton } from "./TranslateButton.jsx"
import { EventInfoButton } from "./EventInfo.jsx"
import { AvatarMenu } from "./AuthorQuickMenu.jsx"
import { ReactionButton } from "./ReactionButton.jsx"
import { emojiNodes } from "./CustomEmoji.jsx"
import { threadHash } from "../net/thread-link.js"

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) { import("../styles/note-actions.css"); import("../styles/note-card.css") }

export function AuthorName({ pubkey }) {
  const p = useProfile(pubkey)
  return <span class="author-name">{emojiNodes(p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…", p?.emoji)}</span>
}

/** A kind 1 note, or a kind 6 repost shown as the reposted note with a "reposted" line. Floating card, as on iOS
 *  (VaultNoteRow), with the iPhone's action row under it: reply, repost, quote, like. A repost's actions act on the
 *  note inside it, zap included. `memoryOnly`: a stranger's note (Global, Hashtag), so quotes and @names inside it
 *  aren't written to Haven /feed. `trusted(pubkey)`: given (the Vault lists), whose avatar, pictures, link-card
 *  previews and quoted notes load; a stranger's wait, or drawing the card would tell their server your IP. Not given
 *  (the feeds), everything loads as before. */
export function NoteCard({ event, memoryOnly = false, showParent = false, footer = null, trusted, reposter = null }) {
  const outside = useOutside()
  const body = <Undeleted ids={gateIds(event)}>{card(event, memoryOnly, showParent, footer, trusted, outside, reposter)}</Undeleted>
  const parent = showParent ? threadRefs(event).parent : null
  return parent ? <ParentNotBlocked event={event} parent={parent} memoryOnly={memoryOnly}>{body}</ParentNotBlocked> : body
}

/** Its children, unless the parent drawn above a reply (ParentPreview, the same fetch) is a blocked person's: then the
 *  reply goes too, as the feed's filter drops a reply to a blocked person once it knows the parent's author
 *  (blocks.js visibleNotes). The parent is fetched for the card, so only this sees who wrote it. */
function ParentNotBlocked({ event, parent, memoryOnly, children }) {
  const ev = useQuote(parentQuote(parent, parentHintRelays(event, parent), parentRefs([event], [parent]).authors[0]), memoryOnly)
  return hiddenWhy(ev, useBlocked()) === "blocked" ? null : children
}

/** Its children, until this account deletes one of `ids` (a post, or the note a repost carries): then nothing, at
 *  once, wherever the card was drawn. */
export function Undeleted({ ids, children }) {
  const key = ids.join()
  const [gone, setGone] = useState(() => ids.some(isDeleted))
  useEffect(() => {
    setGone(ids.some(isDeleted))
    return onActionState(i => { if (ids.includes(i)) setGone(ids.some(isDeleted)) })
  }, [key])
  return gone ? null : children
}

// `footer`: drawn inside the card under the actions (a thread note's reactions).
// `outside(pk)`: on a profile page (outside-web.js), a repost of someone outside your web is its repost line and one
// short line, with nothing of theirs drawn or fetched.
// `reposter`: the thread page's opened note, reached from someone's repost (?by=): their tappable "reposted" line on it.
function card(event, memoryOnly, showParent, footer, trusted, outside, reposter) {
  if (event.kind === GENERIC_REPOST_KIND) return genericRepost(event, memoryOnly, footer, trusted, outside)
  if (event.kind === 6) {
    // The embedded note is only as good as whoever reposted it: unsigned or tampered, it is fetched by id instead,
    // so its pubkey never stands in as the author (whose mesh vault a photo would dial).
    const inner = repostInner(event)
    const target = actionTarget(event)
    if (target) rememberNote(target)
    const open = inner?.id ?? repostedId(event)
    if (inner?.pubkey && outside?.(inner.pubkey)) return outsideRepost(event, footer)
    return (
      <article class="note note-card" data-note-id={target?.id} onClick={open && openThread(open, event.pubkey)} onAuxClick={open && openThread(open, event.pubkey)}>
        {repostLine(event)}
        {inner?.pubkey ? <NoteBody event={inner} memoryOnly={memoryOnly} trusted={trusted} />
          : repostedId(event) ? <FetchedRepost q={{ type: "note", id: repostedId(event), relays: [] }} memoryOnly={memoryOnly} trusted={trusted} />
          : <div class="note-text muted">Repost of a note not included</div>}
        {target && <NoteActions note={target} />}
        {footer}
      </article>
    )
  }
  rememberNote(event)
  return <article class="note note-card" data-note-id={event.id} onClick={openThread(event.id)} onAuxClick={openThread(event.id)}>{reposter && repostLine({ pubkey: reposter })}<NoteBody event={event} memoryOnly={memoryOnly} showParent={showParent} trusted={trusted} /><NoteActions note={event} />{footer}</article>
}

// Tapping a card opens its thread; a tap on a link, a button or a playing video stays with it. A ⌘/Ctrl-click or a
// middle-click opens the thread in a new browser tab, as a link would. `by`: a repost's reposter, carried in the link so
// the thread page still says who reposted it.
const openThread = (id, by = null) => e => {
  if (e.target.closest("a, button, video, audio, .media-box :not(.media-one, .held-media)")) return
  if (e.type === "auxclick" && e.button !== 1) return
  if (e.metaKey || e.ctrlKey || e.button === 1) { open(threadHash(id, by), "_blank", "noopener"); return }
  location.hash = threadHash(id, by)
}

const profileHref = pubkey => `#/profile/${pubkey}`

const repostLine = event =>
  <div class="repost-line"><RepostIcon /><a class="author-link" href={profileHref(event.pubkey)}><AuthorName pubkey={event.pubkey} /></a> reposted</div>

/** A NIP-18 generic repost (kind 16): a repost of anything but a text note, drawn as its own kind, as iOS holds it as
 *  a 6 and draws the original. The embedded copy is used only when its signature checks out (an article, poll or
 *  picture is not a note's text, so an unchecked copy could put words in someone's mouth); else it is fetched by its
 *  e tag or a coordinate. */
function genericRepost(event, memoryOnly, footer, trusted, outside) {
  const inner = genericRepostInner(event)
  const ref = repostRef(event)
  if (inner && outside?.(inner.pubkey)) return outsideRepost(event, footer)
  if (inner) rememberNote(inner)
  const open = inner?.id ?? (ref?.type === "note" ? ref.id : null)
  return (
    <article class="note note-card" data-note-id={inner?.id} onClick={open && openThread(open, event.pubkey)} onAuxClick={open && openThread(open, event.pubkey)}>
      {repostLine(event)}
      {inner ? <><NoteBody event={inner} memoryOnly={memoryOnly} trusted={trusted} /><NoteActions note={inner} /></>
        : ref ? <FetchedRepost q={ref} memoryOnly={memoryOnly} kinds={SHOWN_REPOST_KINDS} trusted={trusted} />
        : <div class="note-text muted">Repost of a post not included</div>}
      {footer}
    </article>
  )
}

/** A repost on a profile page whose note is by someone outside your web: who reposted, and that something was there. */
const outsideRepost = (event, footer) => (
  <article class="note note-card note-outside" data-note-id={event.id}>
    {repostLine(event)}
    <div class="note-text muted">{OUTSIDE_TEXT.repost}</div>
    {footer}
  </article>
)

/** A repost that carried only the e tag (FeedNoteRow+NoteBody fetches the original the same way): the note it points
 *  at, from Haven /feed or the relays, with its own actions. `kinds`: what it may be (a kind 6: a note; a kind 16:
 *  any kind a timeline draws). */
const NOTE_ONLY = new Set([1])
function FetchedRepost({ q, memoryOnly, kinds = NOTE_ONLY, trusted }) {
  const blocked = useBlocked(), ev = useQuote(q, memoryOnly), state = repostState(ev, kinds, blocked), outside = useOutside()
  if (state === "loading") return <div class="note-text muted">Loading the reposted note…</div>
  if (state === "missing") return <div class="note-text muted">The reposted note couldn't be found</div>
  if (state === "blocked") return <div class="note-text muted">{repostHiddenText(hiddenWhy(ev, blocked))}</div>
  if (outside?.(ev.pubkey)) return <div class="note-text muted">{OUTSIDE_TEXT.repost}</div>
  rememberNote(ev)
  return <><NoteBody event={ev} memoryOnly={memoryOnly} trusted={trusted} /><NoteActions note={ev} /></>
}

/** A note's head and body as the feed draws it, without the card's actions (also the composer's live preview).
 *  `trusted`: as NoteCard's; the gate is the note's author (a repost's: the reposted note's). */
export function NoteBody({ event, memoryOnly, showParent = false, trusted }) {
  const ok = trusted ? !!trusted(event.pubkey) : true
  const outside = useOutside()
  const replyTo = replyToPubkey(event) ?? commentParentAuthor(event)
  // A kind 1 reply or a NIP-22 comment on a note: its parent above it, asked on its reachable e/E hints.
  const parent = showParent ? threadRefs(event).parent : null
  return (
    <>
      {parent && <ParentPreview id={parent} relays={parentHintRelays(event, parent)} author={parentRefs([event], [parent]).authors[0]} memoryOnly={memoryOnly} trusted={trusted} />}
      <div class="note-head">
        <AvatarMenu pubkey={event.pubkey} load={ok} />
        <div class="note-byline">
          <div class="note-nameline">
            <a class="author-link" href={profileHref(event.pubkey)}>
              <AuthorName pubkey={event.pubkey} />
            </a>
            <Badges pubkey={event.pubkey} note={event} />
            <time class="note-time" datetime={new Date(event.created_at * 1000).toISOString()} title={new Date(event.created_at * 1000).toLocaleString()}>{ago(event.created_at)}</time>
            <NoteMore note={event} />
          </div>
          {replyTo && <div class="reply-to"><ReplyIcon />reply to {outside?.(replyTo) ? OUTSIDE_TEXT.reply : <Mention pubkey={replyTo} memoryOnly={memoryOnly} />}</div>}
        </div>
      </div>
      {event.kind === SNO_KIND ? <SnoBody event={event} /> : hasKindBody(event) ? <KindBody event={event} memoryOnly={memoryOnly} /> : <NoteText content={event.content} tags={event.tags} author={event.pubkey} memoryOnly={memoryOnly} linkCards images={ok} trusted={trusted} />}
      {event.kind === 1 && <TranslateButton id={event.id} content={event.content} />}
    </>
  )
}

/** ⋯ (share, copy, report, block) at the end of the name row, as on the iPhone (FeedNoteRow+Layout moreMenu). Not
 *  shown before the app is up, nor to a read-only sign-in. */
function NoteMore({ note }) {
  const ctx = actionContext()
  if (!ctx || ctx.signer?.readOnly) return null
  return <MoreMenu note={note} className="note-more" />
}

/** Reply · Repost · Quote · Like · Zap, in the iPhone's order (FeedNoteRow+NoteBody). Not shown before the app is up.
 *  Zap unless turned off in Settings › Post buttons. */
function NoteActions({ note }) {
  const ctx = actionContext()
  const [s, setS] = useState(() => actionState(note.id))
  useEffect(() => {
    setS(actionState(note.id))
    const off = onActionState(id => { if (id === note.id) setS(actionState(id)) })
    if (ctx) loadSent(ctx, note.id)
    return off
  }, [note.id, !!ctx])
  if (!ctx) return null
  const off = ctx.signer?.readOnly ? READ_ONLY_SHORT : "" // greyed out with the reason, rather than failing after a tap
  return (
    <div class="note-actions" role="group" aria-label="Note actions">
      <ActionButton label="Reply" off={off} icon={ICONS.reply} onClick={() => compose("reply", note)} />
      <ActionButton label="Repost" off={off} doneLabel="Reposted" kind="repost" state={s.repost} icon={ICONS.repost} onClick={() => repostWithUndo(ctx, note)} />
      <ActionButton label="Quote" off={off} icon={ICONS.quote} onClick={() => compose("quote", note)} />
      <ReactionButton ctx={ctx} note={note} state={s.like} off={off} />
      {/* Shown only when you can zap (a wallet and Wallet & Zaps › Zap buttons on); else only the sats others sent. */}
      <ZapButton note={note} />
      <EventInfoButton event={note} account={ctx.account} />
    </div>
  )
}

// state: undefined | "busy" | "pending" | "sent" | { error, unlike? }. Sent stays pressed; with `undo` (Like) a tap on it
// takes it back. "pending" (a repost counting down, its Undo in the pill) can't be tapped again.
function ActionButton({ label, doneLabel, kind, state, icon, onClick, off = "", undo = false }) {
  const sent = state === "sent", busy = state === "busy", pending = state === "pending", error = state?.error
  if (off) onClick = undefined
  const name = off ? `${label}. ${off}` : sent ? doneLabel : pending ? `${label}: going out after the countdown. Undo is in the pill` : error ? `${state.unlike ? "Unlike" : label} didn't go out: ${error}. Try again` : busy ? `${label}: sending` : label
  return (
    <button type="button" class={`note-action${kind ? " " + kind : ""}${sent ? " sent" : ""}${error ? " failed" : ""}${off ? " off" : ""}`}
      aria-label={name} title={name} aria-pressed={kind ? sent : undefined} aria-busy={busy || undefined}
      aria-disabled={(sent && !undo) || busy || pending || !!off || undefined} onClick={(sent && !undo) || busy || pending ? undefined : onClick}>
      <svg viewBox="0 0 24 24" width="16" height="16" fill={sent && kind === "like" ? "currentColor" : "none"} stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d={icon} />
      </svg>
    </button>
  )
}

const ICONS = {
  reply: "M21 11.5a8.4 8.4 0 0 1-9 8.4 9.4 9.4 0 0 1-4-.9L3 20.5l1.4-4.2A8 8 0 0 1 3 11.5 8.6 8.6 0 0 1 12 3a8.6 8.6 0 0 1 9 8.5z",
  repost: "M17 2l4 4-4 4M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4M21 13v2a3 3 0 0 1-3 3H3",
  quote: "M14 15c3.5-1 5-3.5 5-7.5V6h-5v5h3M5 15c3.5-1 5-3.5 5-7.5V6H5v5h3",
  heart: "M12 20.5S3.5 15.3 3.5 9.2A4.7 4.7 0 0 1 12 6.4a4.7 4.7 0 0 1 8.5 2.8c0 6.1-8.5 11.3-8.5 11.3z",
}

// The iPhone's arrowshape.turn.up.left.fill, small, before "reply to @name".
const ReplyIcon = () => (
  <svg viewBox="0 0 24 24" width="11" height="11" fill="currentColor" aria-hidden="true"><path d="M10 4 3 11l7 7v-4.2c5 0 8.4 1.6 11 5.2-1-5-4-10-11-11V4z" /></svg>
)

const RepostIcon = () => (
  <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d={ICONS.repost} />
  </svg>
)

/** NoteCard for long lists (profile tabs, the Feed): drawn again only when its note (by id) or another prop changed. */
export const NoteCardMemo = memoCard(NoteCard)
