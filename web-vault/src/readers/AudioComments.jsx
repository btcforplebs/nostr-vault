// Comments and likes on a song or a podcast show or episode (Audio plan B7; iPhone AudioCommentsView, Android
// AudioCommentsView.kt): Like with its count, a box to comment, then the comments newest first with their replies.
// Only people the WoT gate lets in (web + one hop, no blocks or mutes) show. In Now Playing; exported for the podcast
// pages: <AudioComments target={podcastTarget("episode", guid, link)} />.
import { useEffect, useState } from "preact/hooks"
import { actionContext, publishAction } from "../net/actions.js"
import { useBlocks } from "../components/useBlocks.js"
import { useGateWeb } from "../components/useGateWeb.js"
import { AuthorName } from "../components/NoteCard.jsx"
import { followOutboxes } from "../net/relay-suggestions.js"
import { fetchProfiles } from "../net/profiles.js"
import { AudioZap } from "./AudioZap.jsx"
import { commentTemplate, likeTemplate, loadCommentEvents, tallyComments } from "./audio-comments.js"

/** `title`: said above the box when these aren't the comments of what is playing now; `onClose` then closes them. */
export function AudioComments({ target, title = "", onClose = null }) {
  // One box per song or episode: a draft, a reply and a like never carry over to another.
  return target ? <Comments key={target.value} target={target} title={title} onClose={onClose} /> : null
}

function Comments({ target, title, onClose }) {
  const ctx = actionContext()
  const { blocked } = useBlocks(ctx)
  const web = useGateWeb(ctx, blocked)
  const [events, setEvents] = useState([])
  const [loading, setLoading] = useState(true)
  const [draft, setDraft] = useState("")
  const [replyTo, setReplyTo] = useState(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const [likedHere, setLikedHere] = useState(false)
  const read = ctx?.account?.relays?.read ?? []
  const me = String(ctx?.session?.pubkey ?? "").toLowerCase()
  const canSign = !!ctx?.signer && !ctx.signer.readOnly

  useEffect(() => {
    let live = true
    setLoading(true)
    ;(async () => {
      const author = target.author
      const lists = author ? await followOutboxes({ vault: ctx?.vault, follows: [author], relays: read }).catch(() => new Map()) : new Map()
      const got = await loadCommentEvents(target, { readRelays: read, authorRelays: lists.get(author) ?? [] })
      if (!live) return
      setEvents(got)
      setLoading(false)
      const people = [...new Set(got.map(e => e.pubkey))]
      if (people.length && ctx) fetchProfiles(ctx.vault, people, read, { save: false }).catch(() => {})
    })()
    return () => { live = false }
  }, [target.value])

  const tally = tallyComments(events, target, web)
  const liked = likedHere || tally.likers.has(me)
  const likes = tally.likers.size + (likedHere && !tally.likers.has(me) ? 1 : 0)
  const send = async (unsigned) => {
    const { event } = await publishAction(ctx, unsigned)
    setEvents(list => (list.some(e => e.id === event.id) ? list : [...list, event]))
  }
  const like = async () => {
    if (liked || busy) return
    setLikedHere(true)
    try { await send(likeTemplate(target)) } catch { setLikedHere(false) }
  }
  const post = async () => {
    const text = draft.trim()
    if (!text || busy) return
    setBusy(true); setError("")
    try { await send(commentTemplate(target, text, replyTo)); setDraft(""); setReplyTo(null) }
    catch (e) { setError(`Couldn't send the comment (${e?.message ?? e}).`) }
    finally { setBusy(false) }
  }

  return (
    <section class="audio-comments" aria-label="Comments">
      <div class="audio-comments-head">
        <h3 class="music-head">{tally.count ? `Comments · ${tally.count}` : "Comments"}</h3>
        <button type="button" class={`small ${liked ? "on" : ""}`} onClick={like} disabled={!canSign || liked}
          aria-label={liked ? `Liked, ${likes}` : `Like, ${likes}`}>{liked ? "♥" : "♡"} {likes || "Like"}</button>
      </div>
      {title && <p class="muted small audio-comments-for">On “{title}”, which isn't playing now. {onClose && <button type="button" class="link small" onClick={onClose}>Close</button>}</p>}
      {canSign ? (
        <div class="audio-comments-box">
          {replyTo && <p class="muted small">Replying to <AuthorName pubkey={replyTo.pubkey} /> <button type="button" class="link small" onClick={() => setReplyTo(null)}>Cancel</button></p>}
          <textarea rows={2} value={draft} onInput={e => setDraft(e.currentTarget.value)} placeholder={replyTo ? "Write a reply" : "Add a comment"} aria-label={replyTo ? "Write a reply" : "Add a comment"} />
          <button type="button" class="small" onClick={post} disabled={busy || !draft.trim()}>{busy ? "Sending…" : "Send"}</button>
          {error && <p class="error small">{error}</p>}
        </div>
      ) : <p class="muted small">Sign in with a key to like and comment.</p>}
      {!tally.comments.length
        ? <p class="muted small">{loading ? "Loading comments…" : "No comments from your web yet."}</p>
        : <ul class="audio-comment-list">{tally.comments.map(c => (
            <li key={c.id}>
              <Comment c={c} onReply={canSign ? () => setReplyTo(c) : null} zapTarget={c.pubkey !== me ? target : null} />
              {(tally.replies.get(c.id) ?? []).map(r => <div class="audio-reply" key={r.id}><Comment c={r} zapTarget={r.pubkey !== me ? target : null} /></div>)}
            </li>
          ))}</ul>}
    </section>
  )
}

function Comment({ c, onReply = null, zapTarget = null }) {
  return (
    <div class="audio-comment">
      <span class="small"><strong><AuthorName pubkey={c.pubkey} /></strong> <span class="muted">{new Date(c.createdAt * 1000).toLocaleDateString()}</span></span>
      <p>{c.content}</p>
      {onReply && <button type="button" class="link small" onClick={onReply}>Reply</button>}
      {/* Pays the commenter and names the comment and its song or episode (B8). */}
      {zapTarget && <AudioZap pubkey={c.pubkey} target={zapTarget} commentId={c.id} />}
    </div>
  )
}
