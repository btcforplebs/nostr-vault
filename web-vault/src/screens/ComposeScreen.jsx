// Post a note: signed by the user's signer, stored in the in-page Haven first, then sent to the relays
// publishRelays picks (the user's own write list). "#/compose?reply=<id>" and "?quote=<id>"
// (a note card's Reply and Quote) post a reply with NIP-10 tags, or a quote with a q tag and the nevent.
// As on the iPhone: photos, videos and audio (picked, dropped or pasted) go up to the account's media servers as they're
// added and into the note as links with imeta tags, in the order the strip shows (compose/ComposeAttachments.jsx, drag
// or Alt+arrows to reorder); "@" suggests people and tags them;
// what isn't posted yet is kept as a draft. A photo picked while there's text goes in at the cursor
// (compose/draft-model.js). One composer at every width: Preview (beside Post) swaps the editor for the note drawn as
// the feed will draw it, and pressing it again (now Edit) goes back. A reply or quote keeps the note it answers above
// both (Logen, 2026-12-31).
import { useCallback, useEffect, useRef, useState } from "preact/hooks"
import { publishNote, republish, sameUnsent } from "../net/sync.js"
import { markPickedOnly, publishOnly, republishOnly } from "../net/publish-only.js"
import { composeRelays } from "../net/relays-feed.js"
import { RelaysOnlyLine } from "./compose/RelaysOnlyLine.jsx"
import { NOTE_SENT_EVENT, composeTarget, findNote, quoteOf, replyTags } from "../net/actions.js"
import { MAX_PHOTOS, imetaTag, knownMediaServers, uploadPhoto } from "../net/upload.js"
import { MAX_UPLOAD_BYTES, VIDEO_TOO_BIG } from "../net/upload-limit.js"
import { compressImage } from "../net/image-compress.js"
import { previewOf } from "../net/upload-preview.js" // a photo's thumb / a video's poster for Media grids
import { uploadQuality } from "../net/upload-quality.js"
import { AuthorName } from "../components/NoteCard.jsx"
import { NoteText } from "../components/NoteText.jsx"
import { MentionPicker, mentionAt, mentionedPubkeys, toNostr, uniqueToken } from "../components/MentionPicker.jsx"
import { getProfile } from "../net/profiles.js"
import { hashtagTags } from "../net/hashtags.js"
import { Dialog } from "../components/Moderation.jsx"
import { Avatar } from "../components/Avatar.jsx"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { PostResult } from "./compose/PostResult.jsx"
import { canGoBack, goBack } from "../components/nav-depth.js"
import { showToast } from "../components/Toast.jsx"
import { takeKeyboard } from "./compose/keyboard.js"
import { draftKey, forgetIfSent, idbDrafts, reachedRelay } from "./compose/drafts.js"
import { stoppable } from "./compose/stoppable-signer.js"
import { seeded, takeSeed } from "./compose/compose-seed.js"
import { shownPostTags } from "../net/quote-tags.js"
import { PlainRefBar } from "../components/PlainRefBar.jsx"
import { songQuoteTags } from "../readers/song-share.js"
import { ComposeKinds, composeType } from "./compose/ComposeKinds.jsx"
import { ArticleCompose } from "./compose/ArticleCompose.jsx"
import { RecipeCompose } from "./compose/RecipeCompose.jsx"
import { DivineCompose } from "./compose/DivineCompose.jsx"
import { PollCompose } from "./compose/PollCompose.jsx"
import { EmojiPicker } from "../components/ReactionButton.jsx"
import { ComposeEmoji, ComposeVaultPicker } from "./lazy-screens.js"
import { nappletsOn } from "../napplet/flag.js"
import { emojiTags } from "../napplet/emoji-intent.js"
import { HighlightCompose } from "./compose/HighlightCompose.jsx"
import { ListingCompose } from "./compose/ListingCompose.jsx"
import { SEND_ACTIONS, countdownText, sendAction, sendDelaySeconds, startCountdown } from "../net/send-delay.js"
import { EMPTY_DRAFT, addPhotos, hasSomethingToPost, movePhoto, photoToken, placeBody, removePhoto as dropPhoto, slotOrder, updatePhoto, withoutTokens } from "./compose/draft-model.js"
import { ComposeAttachments } from "./compose/ComposeAttachments.jsx"
import { ComposeToolbar } from "./compose/ComposeToolbar.jsx"
import { attachmentOf } from "./compose/vault-attachment.js"
import { ComposePreview } from "./compose/ComposePreview.jsx"
import { isMedia, isVideo, withType } from "./compose/media-kind.js"
import { pastedFiles } from "./compose/pasted-files.js"
import { useKeyboardFrame } from "../components/keyboard-frame.js"
import { SECRET_KEY_BLOCKED, eventHasSecretKey } from "../net/secret-key-leak.js"

// Vite only: the node tests load this file without a CSS loader, and there import.meta.env is undefined.
if (import.meta.env) import("../styles/compose.css")

/** The iPhone's countdown pill (PostActionPill): "Posting in 5s", a bar running down, Undo. */
function SendPill({ pending, onUndo }) {
  const text = countdownText(pending.action, pending.remaining)
  return (
    <div class="send-pill" role="status" aria-label={`${SEND_ACTIONS[pending.action].label} in ${Math.max(1, Math.ceil(pending.remaining))} seconds`}>
      <span class="send-pill-text">{text}</span>
      <span class="send-pill-bar" aria-hidden="true"><span style={{ width: `${Math.min(100, (pending.remaining / pending.total) * 100)}%` }} /></span>
      <button type="button" class="send-pill-undo" onClick={onUndo}>Undo</button>
    </div>
  )
}

// The note being replied to or quoted, under a label saying which.
function ComposeTarget({ mode, note }) {
  // A reply gets the iPhone's compact strip (ComposeView+Chrome): their picture, "Replying to Name", a few lines of
  // the text and no media. A quote keeps the whole note, since it is part of what you post.
  if (mode === "reply") {
    const snippet = replySnippet(note.content)
    return (
      <div class="compose-target compose-replying">
        <Avatar pubkey={note.pubkey} size={32} />
        <div class="compose-replying-text">
          <div class="compose-label">Replying to <AuthorName pubkey={note.pubkey} /></div>
          {snippet && <p class="compose-replying-snippet">{snippet}</p>}
        </div>
      </div>
    )
  }
  return (
    <div class="compose-target">
      <div class="compose-label">{mode === "reply" ? "Replying to" : "Quoting"} <AuthorName pubkey={note.pubkey} /></div>
      <NoteText content={note.content} />
    </div>
  )
}

/** The text of the note being replied to, without its media links and nostr: references, on one line. */
/** The people in the note being replied to or quoted: its author and every p tag (mentions offer them first). */
export const threadPeople = parent => (parent ? [...new Set([parent.pubkey, ...(parent.tags ?? []).filter(t => t[0] === "p" && /^[0-9a-f]{64}$/.test(t[1] ?? "")).map(t => t[1])])] : [])
export const replySnippet = content => content.replace(/https?:\/\/\S+|nostr:\S+/g, " ").replace(/\s+/g, " ").trim()

export { draftKey, idbDrafts } from "./compose/drafts.js"

// Custom emoji still in the text ride along with the draft (only when there are some, so plain drafts stay as they were).
const keptEmojis = (text, emojis, d) => { const t = emojiTags(text, emojis); return t.length ? { ...d, emojis: Object.fromEntries(t.map(([, c, u]) => [c, u])) } : d }
/** What a draft keeps: the text as shown (with @Name tokens), whose each token is, the media already uploaded (in
 *  post order, no ALT: the composer no longer writes it), and its custom emoji. */
export const draftOf = (text, mentions, photos, emojis = {}) => keptEmojis(text, emojis, {
  // Placeholders of photos still going up aren't kept: read back, they'd have nothing behind them.
  text: withoutTokens(text, photos.filter(p => !p.url).map(p => p.id)), mentions: Object.fromEntries(Object.entries(mentions).filter(([t]) => text.includes(t))),
  photos: slotOrder(text, photos).filter(p => p.url).map(({ url, sha256, mime, size, width, height, thumb, image }) => ({ url, sha256, mime, size, width, height, ...(thumb ? { thumb } : {}), ...(image ? { image } : {}) })),
})

export { isAudio, isMedia, isVideo } from "./compose/media-kind.js"
const emptyDraft = d => !d.text.trim() && !d.photos.length

/** Content and tags for a post: tokens -> nostr:npub, photo links where they were placed and the rest appended (as
 *  the iPhone does; draft-model.js placeBody), then the reply or quote's tags, a p tag per mention still in the text,
 *  one imeta per photo in post order, the order the links are in the note. `photos`: the uploaded ones. */
export function buildPost({ text, mentions, photos: picked, target, parent, drop = [], emojis = {} }) {
  const photos = slotOrder(text, picked)
  const body = toNostr(placeBody(text, photos, drop), mentions)
  const base = !parent ? { content: body, tags: [] } : target.mode === "reply" ? { content: body, tags: replyTags(parent) } : quoteOf(parent, body)
  const tags = [...base.tags]
  for (const pk of mentionedPubkeys(text, mentions)) if (!tags.some(t => t[0] === "p" && t[1] === pk)) tags.push(["p", pk])
  for (const p of photos) { const t = imetaTag(p); if (t) tags.push(t) }
  // NIP-24 t tags for the typed #hashtags (ComposeView+Posting), so hashtag feeds find the note.
  for (const t of hashtagTags(text)) if (!tags.some(x => x[0] === "t" && x[1] === t[1])) tags.push(t)
  // NIP-18 q tags for the songs the note embeds (SongShare.quoteTags), so other apps count it as a quote of the song.
  for (const t of songQuoteTags(body)) if (!tags.some(x => x[0] === "q" && x[1] === t[1])) tags.push(t)
  tags.push(...shownPostTags(body, tags)) // and for every other post it shows
  // NIP-30: one emoji tag per custom emoji (picked in the Emoji napplet) still in the text.
  for (const t of emojiTags(text, emojis)) if (!tags.some(x => x[0] === "emoji" && x[1] === t[1])) tags.push(t)
  return { content: base.content, tags }
}

// Pixel size, so readers can reserve the box before the photo or video loads.
async function pixelSize(file) {
  if (/^video\//.test(file.type)) return videoSize(file)
  if (/^audio\//.test(file.type)) return {}
  try { const b = await createImageBitmap(file); const s = { width: b.width, height: b.height }; b.close?.(); return s } catch { return {} }
}

// A video's size from its metadata. A file the browser can't read (or that never answers) just goes without one.
function videoSize(file) {
  return new Promise(resolve => {
    const v = document.createElement("video"), url = URL.createObjectURL(file)
    const done = s => { clearTimeout(timer); v.removeAttribute("src"); v.load(); URL.revokeObjectURL(url); resolve(s) }
    const timer = setTimeout(() => done({}), 5000)
    v.preload = "metadata"; v.muted = true
    v.onloadedmetadata = () => done(v.videoWidth > 0 && v.videoHeight > 0 ? { width: v.videoWidth, height: v.videoHeight } : {})
    v.onerror = () => done({})
    v.src = url
  })
}

let nextPhoto = 0

export { keyboardFrame } from "../components/keyboard-frame.js"

/** `fixed`: the reply or quote to write, instead of the one in the address (the desktop's inline reply under a thread).
 *  `inline`: drawn small, with no title and no copy of the note above it, since the thread is right there. */
export function ComposeScreen(props) {
  const type = props.fixed || props.inline ? "note" : composeType()
  if (type === "article") return <ArticleCompose ctx={props.ctx} />
  if (type === "recipe") return <RecipeCompose ctx={props.ctx} />
  if (type === "divine") return <DivineCompose ctx={props.ctx} />
  if (type === "poll") return <PollCompose ctx={props.ctx} />
  if (type === "highlight") return <HighlightCompose ctx={props.ctx} />
  if (type === "listing") return <ListingCompose ctx={props.ctx} />
  return <NoteCompose {...props} />
}

function NoteCompose({ ctx, fixed = null, inline = false }) {
  // The draft, one model: { text, mentions: { "@Name": pubkey }, photos: [{ id, preview, status: "queued" | "uploading" |
  // "done" | "failed", progress?, error?, file?, url?, alt?, ... }] }. A photo's upload and its place in the text change
  // together (draft-model.js).
  const [draft, setDraft] = useState(EMPTY_DRAFT)
  const { text, mentions, photos, emojis = {} } = draft
  const setText = t => setDraft(d => ({ ...d, text: t }))
  const setMentions = f => setDraft(d => ({ ...d, mentions: typeof f === "function" ? f(d.mentions) : f }))
  const clearDraft = () => setDraft(EMPTY_DRAFT)
  // Emptied after a send: the attachments' local previews go with them.
  const clearSent = () => setDraft(d => { for (const p of d.photos) if (p.preview?.startsWith("blob:")) URL.revokeObjectURL(p.preview); return EMPTY_DRAFT })
  const [view, setView] = useState("write") // "write" | "preview": Preview / Edit in the top bar swaps them
  const [waitPost, setWaitPost] = useState(false) // Post tapped while photos are still going up; "send": its countdown is over too
  const [mention, setMention] = useState(null) // the "@query" at the caret
  const [dragging, setDragging] = useState(false)
  const [busy, setBusy] = useState(false)
  const [result, setResult] = useState(null)
  const [finished, setFinished] = useState(false) // sent, with no page of this app to go back to: Done shows
  const [err, setErr] = useState("")
  // The send counting down: { action, total, remaining }. Nothing is signed until it ends; Undo drops it.
  const [pending, setPending] = useState(null)
  const countdown = useRef(null)
  const [undone, setUndone] = useState(false)
  const unsent = useRef(null) // the signed note no relay took, sent again as it is when Post is tapped on it again
  const [leaving, setLeaving] = useState(false) // the iPhone's "Save this note as a draft?" on Cancel
  // Leaving the composer mid-countdown is an Undo: the note stays as a draft, nothing is signed.
  const leftWaiting = useRef(false)
  leftWaiting.current = !!waitPost
  useEffect(() => () => {
    if (countdown.current?.cancel() || leftWaiting.current) showToast({ key: "compose-left", icon: "warn", message: "Not posted. Your note is saved as a draft." })
  }, [])
  // Read on every render: going from a reply to the Post button keeps this screen mounted and only changes the hash.
  const target = fixed ?? composeTarget()
  // What the composer shows, as of the last render: the countdown posts this when it ends, not what was there at the tap.
  const shown = useRef(null)
  // While the note is being signed and sent nothing in it can change: the note is already built.
  const sending = useRef(false)
  const run = useRef(null) // the send under way: stop() keeps it from going out while the signer still has it
  const here = useRef(true) // false once this composer is gone: a send that ends later moves nobody's page
  useEffect(() => () => { here.current = false }, [])
  // A new note from the Relays feed goes to its relays only (net/publish-only.js); replies and quotes go the usual way.
  const onlyTo = !fixed && !inline && !target ? composeRelays(undefined, ctx.session.pubkey) : null
  const [note, setNote] = useState(null) // { id, event } once looked up; event null when not found

  useEffect(() => {
    setNote(null); setResult(null); setErr(""); setUndone(false)
    if (!target) return
    let live = true
    findNote(ctx, target.id).catch(() => null).then(event => { if (live) setNote({ id: target.id, event }) })
    return () => { live = false }
  }, [target?.mode, target?.id])

  const parent = target && note?.id === target.id ? note.event : null
  useEffect(() => {
    if (parent) fetchProfiles(ctx.vault, [parent.pubkey], uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {})
  }, [parent?.pubkey])
  const waiting = target && note?.id !== target.id

  // The draft for this target: loaded when the target changes, saved on every change after that.
  const drafts = useRef(null)
  drafts.current ??= idbDrafts(ctx.session.pubkey)
  const key = draftKey(target)
  const [loaded, setLoaded] = useState(null) // the key whose draft is in the box
  useEffect(() => {
    let live = true
    // A countdown for the note that was here stops with it (its draft is kept): it would post the next target's text.
    if (countdown.current?.cancel()) { countdown.current = null; setPending(null) }
    setLoaded(null); clearDraft(); setMention(null); setWaitPost(false)
    // A new post handed text by "Post about this" (compose-seed.js) starts with it, under the draft.
    const seed = target ? null : takeSeed()
    drafts.current.get(key).catch(() => null).then(d => {
      if (!live) return
      if (d || seed) setDraft({ text: seeded(d?.text, seed), mentions: d?.mentions ?? {}, emojis: d?.emojis ?? {}, photos: (d?.photos ?? []).map(({ alt, ...p }) => ({ ...p, id: ++nextPhoto, status: "done", preview: p.url })) })
      setLoaded(key)
    })
    return () => { live = false }
  }, [key])
  const saving = useRef(Promise.resolve())
  useEffect(() => {
    if (loaded !== key) return
    const d = draftOf(text, mentions, photos, emojis)
    // One write after another, so an older one can't land last.
    saving.current = saving.current.then(() => (emptyDraft(d) ? drafts.current.delete(key) : drafts.current.put(key, d))).catch(() => {})
  }, [text, mentions, photos, emojis, loaded])

  // Photos: hashed, signed and uploaded one at a time (one signer prompt after another), the moment they're added. A
  // photo removed before its turn is skipped (no signer prompt); one going up is stopped.
  const servers = useRef(null)
  const queue = useRef(Promise.resolve())
  const stops = useRef(new Map()) // id -> AbortController, while it waits or goes up
  useEffect(() => () => { for (const c of stops.current.values()) c.abort() }, [])
  const update = (id, patch) => setDraft(d => updatePhoto(d, id, patch))
  const upload = (id, file) => {
    const stop = new AbortController()
    stops.current.get(id)?.abort()
    stops.current.set(id, stop)
    update(id, { status: "uploading", error: "", progress: undefined })
    queue.current = queue.current.then(async () => {
      if (stop.signal.aborted) return
      try {
        servers.current ??= await knownMediaServers(ctx)
        const onProgress = progress => update(id, { progress })
        const ready = await compressImage(file, { quality: uploadQuality() }) // Standard: 2048 px JPEG, no metadata; a video as it is
        const [size, up] = await Promise.all([pixelSize(ready), uploadPhoto(ready, { ctx, servers: servers.current, signal: stop.signal, onProgress, preview: previewOf })])
        if (!stop.signal.aborted) { keepCaret(photoToken(id), up.url); update(id, { ...size, ...up, status: "done", file: null, progress: undefined }) }
      } catch (e) { if (!stop.signal.aborted) update(id, { status: "failed", error: String(e?.message ?? e), progress: undefined }) }
      finally { if (stops.current.get(id) === stop) stops.current.delete(id) }
    })
  }
  // A placeholder becoming its link changes the text under someone typing: the caret stays where it was in their words
  // (a value set from code would otherwise throw it to the end).
  const keepCaret = (token, url) => {
    const el = box.current
    if (!el || document.activeElement !== el) return
    const at = el.value.indexOf(token)
    if (at < 0) return
    const shift = n => (n > at ? n + url.length - token.length : n)
    const [a, b] = [shift(el.selectionStart), shift(el.selectionEnd)]
    requestAnimationFrame(() => { if (document.activeElement === el) el.setSelectionRange(a, b) })
  }
  // After a pick the caret goes back in the text, just after what went in, to keep typing.
  const caretAfter = token => requestAnimationFrame(() => {
    const el = box.current, at = el?.value.indexOf(token) ?? -1
    if (at < 0) return
    const c = at + token.length + (el.value[at + token.length] === "\n" ? 1 : 0)
    el.focus(); el.setSelectionRange(c, c)
  })
  // Emoji: the Emoji napplet when napplets are on (src/napplet/flag.js; it opens by intent and also offers your custom
  // emoji), else the reaction picker's sheet. A pick goes in at the caret; a custom one keeps its picture for the tag.
  const [emojiOpen, setEmojiOpen] = useState(false)
  const addEmoji = ({ text: piece, tag }) => {
    if (sending.current) return
    const el = box.current
    setDraft(d => {
      const at = el?.selectionStart ?? d.text.length
      const end = el?.selectionEnd ?? at
      const before = d.text.slice(0, at), after = d.text.slice(end)
      const pad = tag && before && !/\s$/.test(before) ? " " : ""
      const ins = pad + piece + (tag && !/^\s/.test(after) ? " " : "")
      const caret = before.length + ins.length
      requestAnimationFrame(() => { const e = box.current; if (e) e.setSelectionRange(caret, caret) })
      return { ...d, text: before + ins + after, emojis: tag ? { ...(d.emojis ?? {}), [tag[1]]: tag[2] } : d.emojis }
    })
  }
  // Added once the note is with the signer it couldn't be in it, and would be cleared with it: said, not taken.
  const goingOut = () => { if (sending.current) setErr("Not added: your note is already going out."); return sending.current }
  const addFiles = files => {
    const picked = [...files].map(withType).filter(isMedia)
    if (!picked.length || goingOut()) return
    // A video over the limit is refused before it is read; what was picked with it still goes in.
    const media = picked.filter(f => !(isVideo(f) && f.size > MAX_UPLOAD_BYTES))
    setErr(media.length < picked.length ? VIDEO_TOO_BIG : "")
    if (!media.length) return
    const el = box.current
    setDraft(d => {
      const room = MAX_PHOTOS - d.photos.length
      if (media.length > room) setErr(`A note can carry ${MAX_PHOTOS} attachments.`)
      const added = media.slice(0, Math.max(0, room)).map(file => ({ id: ++nextPhoto, file, preview: URL.createObjectURL(file), status: "queued" }))
      queueMicrotask(() => added.forEach(p => upload(p.id, p.file)))
      const next = addPhotos(d, added, el?.selectionStart, el?.selectionEnd)
      if (added.length && next.text !== d.text) caretAfter(photoToken(added[added.length - 1].id))
      return next
    })
  }
  // Picked from the Vault (compose/VaultMediaPicker.jsx): already on your media servers, so each goes in as its link,
  // done, at the cursor as a picked file would, with nothing to upload.
  const [vaultOpen, setVaultOpen] = useState(false)
  const addFromVault = blobs => { setVaultOpen(false); addReady(next => blobs.map(b => attachmentOf(b, next()))) }
  // Attachments already up (a Vault pick, a nostr.build GIF): `make(next)` builds them with ids from `next()`.
  const addReady = make => {
    if (goingOut()) return
    setErr("")
    const el = box.current
    setDraft(d => {
      const added = make(() => ++nextPhoto).slice(0, Math.max(0, MAX_PHOTOS - d.photos.length))
      let next = addPhotos(d, added.map(p => ({ ...p, url: undefined })), el?.selectionStart, el?.selectionEnd)
      for (const p of added) next = updatePhoto(next, p.id, p)
      if (added.length && next.text !== d.text) caretAfter(added[added.length - 1].url)
      return next
    })
  }
  // The organizer's drag or Alt+arrow: photo `id` to position `to` of the post order (compose/draft-model.js movePhoto).
  const movePhotoTo = (id, to) => { if (!sending.current) setDraft(d => movePhoto(d, id, to)) }
  const removePhoto = id => {
    if (sending.current) return
    stops.current.get(id)?.abort(); stops.current.delete(id)
    const p = photos.find(x => x.id === id)
    if (p?.preview?.startsWith("blob:")) URL.revokeObjectURL(p.preview)
    setDraft(d => dropPhoto(d, id))
  }
  const picker = useRef(null)

  // Mentions: the "@query" at the caret opens the picker; picking swaps it for the person's "@Name" token.
  const box = useRef(null)
  // Opened from Reply or Quote: the composer starts at its top (not at the thread's scroll, which hid the "Replying
  // to" strip) and the cursor goes in the box with the keyboard up (compose/keyboard.js). The reply box under a thread
  // (inline) waits to be tapped.
  useEffect(() => {
    if (inline) return
    globalThis.scrollTo?.(0, 0)
    takeKeyboard(box.current)
  }, [target?.mode, target?.id])
  const track = el => setMention(mentionAt(el.value, el.selectionStart))
  const pick = useCallback(pk => {
    const el = box.current, at = mentionAt(el.value, el.selectionStart)
    if (sending.current || !at) return setMention(null)
    const token = uniqueToken(getProfile(pk)?.name, pk, mentions)
    const next = el.value.slice(0, at.start) + token + " " + el.value.slice(at.end)
    const caret = at.start + token.length + 1
    setText(next); setMentions(m => ({ ...m, [token]: pk })); setMention(null)
    requestAnimationFrame(() => { el.focus(); el.setSelectionRange(caret, caret) })
  }, [mentions])
  const closePicker = useCallback(() => setMention(null), [])

  const goingUp = photos.filter(p => p.status !== "done" && p.status !== "failed").length
  const uploading = goingUp > 0
  const ready = photos.filter(p => p.status === "done")
  // Post waits only on uploads still going: tapped meanwhile, it posts by itself once they're up.
  const canPost = !busy && !pending && !waitPost && hasSomethingToPost(text, photos) && (!target || parent)
  const notReady = photos.filter(p => p.status !== "done").map(p => p.id)
  useEffect(() => {
    if (!waitPost || uploading) return
    setWaitPost(false)
    // ✕ on the only photo while Post waited backs out of the post: with nothing left, nothing is sent (Tron, #1510).
    if (!hasSomethingToPost(text, photos)) return
    if (waitPost === "send") finish()
    else post()
  }, [waitPost, uploading])

  // The note as the composer shows it now, ready to sign, or null with why not under the box.
  shown.current = { text, mentions, photos, emojis, target, parent }
  const buildShown = () => {
    const now = shown.current, isUp = p => p.status === "done"
    const failed = now.photos.filter(p => p.status === "failed").length
    let built
    try { built = buildPost({ ...now, photos: now.photos.filter(isUp), drop: now.photos.filter(p => !isUp(p)).map(p => p.id) }) } catch (e) { setErr(String(e?.message ?? e)); return null }
    const why = failed ? (failed === 1 ? "A photo didn't upload. Retry it or remove it, then post." : `${failed} photos didn't upload. Retry or remove them, then post.`)
      // Never an empty kind 1, whatever led here (Tron, #1510).
      : !built.content.trim() || !hasSomethingToPost(now.text, now.photos) ? "There's nothing to post yet."
      // A secret key is never posted; the text stays so it can be taken out (net/secret-key-leak.js). The signer checks too.
      : eventHasSecretKey(built) ? SECRET_KEY_BLOCKED : ""
    if (why) setErr(why)
    return why ? null : built
  }
  // The iPhone's send delay: a few seconds' wait (Settings › Send Delay), then the note as it is by then is signed and
  // sent. The tray stays open meanwhile, so it is built again when the countdown ends.
  const post = () => {
    setErr(""); setResult(null); setUndone(false)
    if (uploading) return setWaitPost(true)
    if (!buildShown()) return
    const action = sendAction(target), seconds = sendDelaySeconds()
    if (seconds > 0) setPending({ action, total: seconds, remaining: seconds })
    countdown.current = startCountdown({
      seconds,
      onTick: remaining => setPending(p => p && { ...p, remaining }),
      onDone: () => { countdown.current = null; setPending(null); finish() },
    })
  }
  // A photo added during the countdown is still going up when it ends: the note waits for it, then goes at once.
  const finish = () => {
    if (shown.current.photos.some(p => p.status !== "done" && p.status !== "failed")) return setWaitPost("send")
    const built = buildShown()
    if (built) send(built)
  }
  // Cancel: an empty box just closes; one with a note asks, as the iPhone does. The draft is already saved, so Save
  // Draft only closes; Discard deletes it first. A countdown running is stopped either way, and so is a note still
  // waiting for the signer: approved later, it isn't sent (compose/stoppable-signer.js).
  const cancel = () => {
    undo(); setWaitPost(false)
    if (text.trim() || photos.length) setLeaving(true)
    else goBack()
  }
  const discard = async () => {
    run.current?.stop()
    await saving.current
    await drafts.current.delete(key).catch(() => {})
    setLoaded(null) // so the cleared box isn't saved back over it
    clearDraft(); setLeaving(false)
    goBack()
  }
  const undo = () => { if (countdown.current?.cancel()) { countdown.current = null; setPending(null); setUndone(true); box.current?.focus() } }
  // Once a relay has the note, its text and attachments are cleared and its draft deleted (compose/drafts.js
  // forgetIfSent), then the composer closes back to where it was opened, as the iPhone's sheet does. Opened as the
  // first page there's nowhere to go back to, so the result stays with a Done button; the reply box under a thread
  // (inline) stays, empty, for the next reply. A note no relay took, or a send that failed, keeps its text and
  // attachments here with its errors, to try again.
  const send = async ({ content, tags }) => {
    setBusy(true); sending.current = true
    const signer = run.current = stoppable(ctx.signer)
    try {
      // The same note again after no relay took it: that signed note is sent again, not a second one (it's already in
      // this browser's vault).
      const again = sameUnsent(unsent.current, { content, tags: onlyTo ? markPickedOnly(tags) : tags }) ? unsent.current : null
      const sent = onlyTo ? await (again ? republishOnly(again, onlyTo) : publishOnly(ctx.vault, signer, ctx.session.pubkey, 1, content, onlyTo, tags))
        : again ? await republish(again, ctx.account.relays.write)
        : await publishNote(ctx.vault, signer, ctx.session.pubkey, content, ctx.account.relays.write, tags)
      unsent.current = reachedRelay(sent) ? null : sent.event
      setResult(sent)
      setMention(null)
      if (reachedRelay(sent) && sent.event) globalThis.dispatchEvent?.(new CustomEvent(NOTE_SENT_EVENT, { detail: sent.event }))
      const cleared = await forgetIfSent(sent, { stopSaving: () => setLoaded(null), clear: clearSent, saving, drafts: drafts.current, key })
      if (!here.current) return // they left while it was going out
      if (!cleared) setErr(NOT_SENT)
      else if (inline) setLoaded(key) // saving again, for the next reply
      else if (canGoBack()) history.back()
      else setFinished(true)
    } catch (e) { if (!signer.stopped()) setErr(String(e?.message ?? e)) } finally { setBusy(false); sending.current = false; run.current = null }
  }

  const title = !target ? "New Note" : target.mode === "reply" ? "Reply" : "Quote"
  const postLabel = busy ? (ctx.signer.method === "nip46" ? "Waiting for your signer…" : `${SEND_ACTIONS[sendAction(target)].label}…`) : waitPost ? "Waiting for uploads…" : target?.mode === "reply" ? "Reply" : "Post"
  const keyboard = useKeyboardFrame(!inline)
  const postButton = cls => <button class={cls} disabled={!canPost} onClick={post} aria-busy={busy || waitPost || undefined}>{postLabel}</button>
  // Built only while it shows: the editor alone is drawn as you type.
  const previewing = !inline && view === "preview"
  const flipView = () => {
    const next = previewing ? "write" : "preview"
    setView(next)
    if (next === "write") requestAnimationFrame(() => box.current?.focus())
    else { setMention(null); box.current?.blur?.() } // the keyboard goes down so the preview has the screen
  }
  const preview = previewing && <ComposePreview pubkey={ctx.session.pubkey} uploading={goingUp} deps={[text, mentions, emojis, ready.map(p => p.url).join("\u0000"), parent?.id]}
    build={() => buildPost({ text, mentions, photos: ready, target, parent, drop: notReady, emojis })} />
  return (
    <main class={`screen ${inline ? "compose-inline" : `compose-sheet${keyboard ? " keyboard" : ""} view-${view}`}`}
      style={keyboard ? { "--kb-top": `${keyboard.top}px`, "--kb-height": `${keyboard.height}px` } : undefined}>
      {pending && <SendPill pending={pending} onUndo={undo} />}
      {/* The iPhone's compose sheet: Cancel, and Post at the top right (ComposeView+Chrome). The title is for screen
          readers only, so a long Post label ("Waiting for your signer…") has room (Logen, 2026-11-03). */}
      {!inline && <header class="compose-bar">
        <button type="button" class="compose-cancel" onClick={cancel}>Cancel</button>
        <h2 class="sr-only">{title}</h2>
        <div class="compose-bar-end">
          <button type="button" class="compose-preview-toggle" aria-pressed={previewing} onClick={flipView}>{previewing ? "Edit" : "Preview"}</button>
          {postButton("compose-post")}
        </div>
      </header>}
      {!target && !inline && <ComposeKinds type="note" />}
      {onlyTo && <RelaysOnlyLine relays={onlyTo} />}
      {waiting && !inline && <p class="status-line">Finding the note…</p>}
      {target && note?.id === target.id && !parent && <p class="error status-line">That note couldn't be found, so there's nothing to {target.mode} to.</p>}
      {parent && !inline && <ComposeTarget mode={target.mode} note={parent} />}
      <div class={inline ? "compose-split-off" : "compose-split"}>
      <div class={dragging ? "compose-area dragging" : "compose-area"}
        onDragOver={e => { if ([...(e.dataTransfer?.types ?? [])].includes("Files")) { e.preventDefault(); setDragging(true) } }}
        onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget)) setDragging(false) }}
        onDrop={e => { if (!e.dataTransfer?.files?.length) return; e.preventDefault(); setDragging(false); addFiles(e.dataTransfer.files) }}>
        {!inline && <span class="compose-avatar" aria-hidden="true"><Avatar pubkey={ctx.session.pubkey} size={40} /></span>}
        <textarea ref={box} class="compose" rows={inline ? 2 : 6} value={text} aria-label={title} readOnly={!!pending || busy}
          placeholder={target?.mode === "reply" ? "Write your reply" : target ? "Add your comment" : "What's happening?"}
          aria-autocomplete="list" aria-expanded={!!mention} aria-controls={mention ? "mention-picker" : undefined}
          onInput={e => { setText(e.currentTarget.value); track(e.currentTarget) }}
          onKeyUp={e => { if (e.key.startsWith("Arrow") && !mention) track(e.currentTarget) }} onClick={e => track(e.currentTarget)}
          onPaste={e => { const files = pastedFiles(e.clipboardData); if (files.length) { e.preventDefault(); addFiles(files) } }} />
        {mention && <MentionPicker ctx={ctx} query={mention.query} onPick={pick} onClose={closePicker} input={box} thread={threadPeople(parent)} />}
        {!pending && !busy && <PlainRefBar text={text} setText={setText} field={box} />}
        <ComposeAttachments photos={slotOrder(text, photos)} locked={busy} onMove={movePhotoTo} onRetry={id => { const p = photos.find(x => x.id === id); if (p?.file && !sending.current) upload(id, p.file) }} onRemove={removePhoto} />
        {photos.filter(p => p.status === "failed").map(p => <p key={p.id} class="error small compose-photo-error">{p.error}</p>)}
        <div class="compose-tools">
          <ComposeToolbar full={photos.length >= MAX_PHOTOS} off={!!pending || busy} onPhoto={() => setVaultOpen(true)} addFiles={addFiles} addReady={addReady}
            onError={setErr} onDone={() => box.current?.focus()} />
          {vaultOpen && <ComposeVaultPicker ctx={ctx} room={MAX_PHOTOS - photos.length} onPick={addFromVault} onFailed={why => { setVaultOpen(false); setErr(why) }}
            onDevice={() => { setVaultOpen(false); picker.current.click() }} onClose={() => { setVaultOpen(false); box.current?.focus() }} />}
          <input ref={picker} type="file" accept="image/*,video/*,audio/*" multiple hidden onChange={e => { addFiles(e.currentTarget.files); e.currentTarget.value = "" }} />
          <button type="button" class="small compose-add-emoji" disabled={!!pending || busy} onClick={() => setEmojiOpen(true)} aria-label="Emoji" title="Emoji">
            <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M8.5 14.5a4.5 4.5 0 0 0 7 0" /><path d="M9 9.5h.01M15 9.5h.01" /></svg>
          </button>
          {emojiOpen && (nappletsOn()
            ? <ComposeEmoji ctx={ctx} onFailed={why => { setEmojiOpen(false); setErr(why) }} onPick={addEmoji} onClose={() => { setEmojiOpen(false); box.current?.focus() }} />
            : <EmojiPicker ctx={ctx} title="Add Emoji" action="Add" onPick={(e, c) => addEmoji(c ? { text: e, tag: ["emoji", c.code, c.url] } : { text: e })} onClose={() => { setEmojiOpen(false); box.current?.focus() }} />)}
          {photos.length > 0 && <span class="muted small">{photos.length} of {MAX_PHOTOS}</span>}
          {loaded === key && (text.trim() || ready.length > 0) && !result && <span class="muted small compose-draft">Draft saved</span>}
        </div>
      </div>
      {preview}
      </div>
      {inline && postButton("primary")}
      {leaving && (
        <Dialog label="Save this note as a draft?" onClose={() => setLeaving(false)}>
          <h3>Save this note as a draft?</h3>
          {notReady.length > 0 && <p class="muted small">{notReady.length === 1 ? "One attachment hasn't uploaded, so the draft won't have it." : `${notReady.length} attachments haven't uploaded, so the draft won't have them.`}</p>}
          <div class="mod-row compose-leave">
            <button type="button" class="primary" onClick={() => { run.current?.stop(); setLeaving(false); goBack() }}>Save Draft</button>
            <button type="button" class="danger" onClick={discard}>Discard</button>
          </div>
        </Dialog>
      )}
      {undone && !pending && !result && <p class="muted small compose-undone" role="status">Not sent. Nothing was signed, and your note is still here.</p>}
      {err && <p class="error">{err}</p>}
      {result && <PostResult result={result} />}
      {finished && <button type="button" class="primary compose-done" onClick={() => { location.hash = "#/feed" }}>Done</button>}
    </main>
  )
}

/** Whether any relay other than this machine's own took the note (compose/drafts.js). */
export { reachedRelay } from "./compose/drafts.js"
/** Under a note no relay took: it's all still in the box. */
export const NOT_SENT = "Not sent to any relay. Your text and attachments are still here: try again."
