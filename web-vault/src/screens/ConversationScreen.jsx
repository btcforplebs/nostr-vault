// One conversation (iPhone DMThreadView): their messages on the left, the user's on the right, a field and Send at
// the bottom. Sending is NIP-17 through net/dms.js; the sent text shows at once and stays in memory only. A photo
// (picked, pasted or dropped, one per message) is cleaned (net/dm-photo.js), encrypted and uploaded first, then sent as a
// kind 15 file message after the text (net/dm-file.js).
import { useEffect, useRef, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { NoteText } from "../components/NoteText.jsx"
import { ago } from "../components/time.js"
import { useBlocks } from "../components/useBlocks.js"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { dmPrefill, dropFailed, getMessages, hasLegacy, sendMessage, sendFailure, threadShown, warmDmRelays } from "../net/dms.js"
import { preparePhoto } from "../net/dm-photo.js"
import { encryptedPhoto } from "../net/dm-file.js"
import { prepareVideo, isVideoFile } from "../net/dm-video.js"
import { markRead } from "../net/dm-read.js"
import { lockedFileServers, mediaServers, uploadPhoto } from "../net/upload.js"
import { useMessages, SignerTrouble, AuthTrouble, OpenMore } from "./MessagesScreen.jsx"
import { useChatScroll } from "../components/chat-scroll.js"
import { canGoBack } from "../components/nav-depth.js"
import { useKeyboardFrame } from "../components/keyboard-frame.js"
import { SECRET_KEY_BLOCKED, containsSecretKey } from "../net/secret-key-leak.js"
import { MissedNames, PeerFace, PeerName } from "../components/DmPeer.jsx"
import { isRoom, membersOf } from "../net/dm-room.js"
import { ReactBubble } from "../components/BubbleReact.jsx"
import { removeDmReaction, sendDmReaction } from "../net/dm-react.js"
import { useChatMentions } from "../components/ChatMentions.jsx"
import { dmReactionsFor } from "../net/msg-reactions.js"
import { DmReplyBar, DmReplyQuote } from "../components/DmReply.jsx"
import { parentIn } from "../net/dm-reply.js"

/** Return sends, as on the Mac app and every desktop chat; Shift or Option + Return is a new line. On a touch screen
 *  Return is a new line and Send is the button, as on the iPhone. Never mid-composition (an IME's Return picks a word). */
export const sendsOnEnter = (e, touch) => e.key === "Enter" && !e.shiftKey && !e.altKey && !e.isComposing && e.keyCode !== 229 && !touch
/** Back: to where you came from, or to Messages on a cold #/dm/ link (history.back() would leave the site, B10). */
export const backToMessages = (win = globalThis) => { if (canGoBack(win)) win.history.back(); else win.location.hash = "#/messages" }
/** The composer's distance from the layout viewport's bottom while a phone keyboard is up: the keyboard covers the
 *  bottom of the layout viewport, and `position: sticky` counts from there, so the box sat under it (B8). null: no
 *  keyboard (the stylesheet's offset above the tab bar applies). */
export const keyboardLift = (frame, layoutHeight) => frame ? Math.max(0, Math.round(layoutHeight - frame.top - frame.height)) : null
const coarse = () => globalThis.matchMedia?.("(pointer: coarse)").matches ?? false
const fiveLines = el => { const cs = getComputedStyle(el); return parseFloat(cs.lineHeight || "20") * 5 + parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom) + 2 }

// A pasted image can come without a type; preparePhoto decides whether it's a drawable image.
const isImageFile = f => !f.type || /^image\//.test(f.type)
// A video goes locked too (net/dm-video.js); one photo or video per message.
const isAttachable = f => isImageFile(f) || isVideoFile(f)

export function ConversationScreen({ ctx, peer }) {
  const { messages, note, trouble, retry, refresh, more, loaded } = useMessages(ctx)
  const { blocked } = useBlocks(ctx)
  const lift = keyboardLift(useKeyboardFrame(coarse()), globalThis.document?.documentElement.clientHeight ?? 0)
  // A link may start the box with a message (DMThreadView initialMessage): typed in, never sent until Send.
  const [text, setText] = useState(() => dmPrefill().text)
  const [status, setStatus] = useState("")
  const [photo, setPhoto] = useState(null) // { file, preview } ready to upload with the next send
  const [preparing, setPreparing] = useState(false) // a photo being redrawn: Send waits for it
  const [dragging, setDragging] = useState(false)
  const [replying, setReplying] = useState(null) // the message the next send replies to (net/dm-reply.js)
  const end = useRef(null)
  const thread = useRef(null)
  const picker = useRef(null)
  const field = useRef(null)
  // Grows with the text up to five lines, then scrolls (DMThreadView lineLimit(1...5)); back to one line once sent.
  useEffect(() => { const el = field.current; if (el) { el.style.height = "auto"; el.style.height = `${Math.min(el.scrollHeight, fiveLines(el))}px` } }, [text])
  const me = ctx.session.pubkey
  // A room (several people, net/dm-room.js): each bubble names its sender, a reply goes to everyone, no calls (they
  // are one-to-one). It is closed only when everyone else in it is blocked; a blocked member's messages are hidden.
  const room = isRoom(peer)
  const members = membersOf(peer)
  const isBlocked = members.length > 0 && members.every(pk => blocked.has(pk))
  const rows = threadShown(messages, peer, { blocked, me })
  const followsPk = pk => ctx.account.follows.includes(pk)
  // @ suggests the people in this conversation; a pick goes out as nostr:nprofile, never as a p tag (ChatMentions.jsx).
  const mentions = useChatMentions({ field, text, setText, members, me, follows: ctx.account.follows, blocked })
  // Hold a bubble to react, or to take your reaction back (dm-react.js); a failure says so under the box.
  const canReact = !note && !isBlocked
  const reactTo = (m, a) => (a.remove ? removeDmReaction(ctx, peer, a.remove) : sendDmReaction(ctx, peer, m, a.react, { custom: a.custom }))
    .catch(err => setStatus(sendFailure(err)))
  // Reactions in this conversation (kind 7 rumors, dms.js `reactions`), as chips on the message each names.
  const chipsOf = dmReactionsFor(getMessages().reactions, peer, { me, blocked })
  // Swipe a bubble left, or Reply in its hold bar: the next message answers it (an e tag, dms.js) until sent or ×.
  const startReply = m => { setReplying(m); field.current?.focus() }
  useEffect(() => setReplying(null), [peer])

  useEffect(() => { const { text: t, hash } = dmPrefill(); if (t) history.replaceState(history.state, "", hash) }, [])
  useEffect(() => { fetchProfiles(ctx.vault, members, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {}) }, [peer])
  // Their DM relays and mine, looked up now so the first Send goes straight out.
  useEffect(() => { if (!note) warmDmRelays(ctx, peer) }, [peer, note])
  // To the bottom only while you are there or just sent; reading older ones, nothing moves you (chat-scroll.js, A3).
  useChatScroll({ end, thread, rows, me, key: peer })
  // What's on screen is read: on opening, and as messages land while the tab is in front (DMThreadView markAsRead).
  useEffect(() => {
    const read = () => { if (document.visibilityState !== "hidden" && !isBlocked) markRead(me, rows) }
    read()
    document.addEventListener("visibilitychange", read)
    return () => document.removeEventListener("visibilitychange", read)
  }, [peer, rows.length, isBlocked])

  const clearPhoto = () => setPhoto(p => { if (p) URL.revokeObjectURL(p.preview); return null })
  useEffect(() => clearPhoto, [peer])
  const attach = async files => {
    const file = [...(files ?? [])].find(isAttachable)
    if (!file || preparing) return
    setStatus(""); setPreparing(true)
    const video = isVideoFile(file)
    try {
      const ready = video ? await prepareVideo(file) : await preparePhoto(file)
      clearPhoto()
      setPhoto({ file: ready, preview: URL.createObjectURL(ready), video })
    } catch (err) { setStatus(err?.message || `Couldn't read that ${video ? "video" : "photo"}.`) } finally { setPreparing(false) }
  }

  const send = async e => {
    e.preventDefault()
    // Each @Name picked from the list goes out as nostr:nprofile… (no p tag in a DM).
    const t = mentions.resolve(text.trim()).content
    if ((!t && !photo) || preparing) return
    // A secret key never goes out, and the box keeps it so it can be taken out (net/secret-key-leak.js).
    if (containsSecretKey(t)) return setStatus(SECRET_KEY_BLOCKED)
    // As on the iPhone: the box clears and the bubble shows at once ("Sending…"); the next message can be typed and
    // sent straight away. A send that fails stays in the thread as "Not sent" with Try again (net/dms.js).
    const sending = photo
    const replyTo = replying?.rid ?? null
    setText(""); setStatus(""); mentions.clear(); setReplying(null); if (sending) setPhoto(null)
    field.current?.focus()
    try {
      await sendMessage(ctx, peer, t, sending ? {
        replyTo,
        preview: `${t ? `${t}\n` : ""}(${sending.video ? "video" : "photo"})`,
        // Encrypted before it goes up (dm-file.js): the server gets ciphertext, the key goes inside the sealed kind 15.
        prepare: async () => encryptedPhoto(sending.file, { upload: async f => uploadPhoto(f, { ctx, servers: lockedFileServers(await mediaServers(ctx)), raw: true }) }),
      } : { replyTo })
    } catch (err) { setStatus(sendFailure(err)) } finally { if (sending) URL.revokeObjectURL(sending.preview) }
  }

  return (
    <main class="screen dm-screen">
      <header class="screen-head">
        <button class="small" onClick={() => backToMessages()}>Back</button>
        <h2 class="dm-title"><PeerFace id={peer} size={24} follows={ctx.account.follows} /><PeerName id={peer} /></h2>
        {!room && <a class="small button" href={`#/profile/${peer}`}>Profile</a>}
      </header>
      {room && <nav class="dm-members" aria-label="People in this conversation">{members.map(pk => <a key={pk} href={`#/profile/${pk}`}><AuthorName pubkey={pk} /></a>)}</nav>}
      {note && <div class="status-line">Your messages can't be read here ({note}).</div>}
      <SignerTrouble trouble={trouble} retry={retry} />
      <AuthTrouble refresh={refresh} />
      <OpenMore ctx={ctx} more={more} />
      {hasLegacy(rows) && <div class="status-line" role="note">Some messages use NIP-04 (legacy encryption). New messages default to NIP-17.</div>}
      {isBlocked && <div class="status-line">{room ? "You blocked everyone else here, so their messages are hidden and you can't message them." : "You blocked this person, so their messages are hidden here and you can't message them."}</div>}
      <div class="dm-thread" ref={thread}>
        {!rows.length && !note && (loaded ? <p class="empty">Start a conversation</p> : <BubbleSkeletons />)}
        {rows.map(m => {
          const bubble = (
          <ReactBubble key={m.from === me ? m.id : undefined} dataId={m.from === me ? m.id : undefined} class={`dm-bubble${m.from === me ? " mine" : ""}${m.pending ? " pending" : ""}${m.failed ? " failed" : ""}`}
            ctx={ctx} chips={chipsOf(m.rid)} mine={m.from === me} load={from => from.every(pk => pk === me || followsPk(pk))}
            react={m.rid && !m.pending && !m.failed && canReact ? a => reactTo(m, a) : null}
            onReply={m.rid && !m.pending && !m.failed && canReact ? () => startReply(m) : null}>
            {/* depth={1} stops DM text building quote cards, which would query relays the sender names and write
                into /feed; dm keeps video links as links and names only people already in memory (no profile fetch), and a stranger’s
                images wait for a tap. */}
            {room && m.from !== me && <span class="dm-sender"><AuthorName pubkey={m.from} /></span>}
            {m.replyTo && <DmReplyQuote parent={parentIn(rows, m.replyTo)} me={me} />}
            <NoteText content={m.content} depth={1} dm images={m.from === me || followsPk(m.from)} />
            {m.failed
              ? <span class="dm-meta dm-failed" role="alert">Not sent<MissedNames missed={m.missed} /> · <button type="button" class="link" onClick={() => m.resend().catch(err => setStatus(sendFailure(err)))}>Try again</button> · <button type="button" class="link" onClick={() => dropFailed(m.id)}>Remove</button></span>
              : <span class="dm-meta">{m.pending ? "Sending…" : ago(m.at)}{m.legacy ? " · NIP-04" : ""}</span>}
          </ReactBubble>
          )
          // Their messages carry their face at the bubble's foot (DMThreadView's 28 pt avatar). A stranger's picture
          // still waits (`follows`): drawn here it would tell their server you opened the conversation.
          return m.from === me ? bubble : (
            <div key={m.id} data-id={m.id} class="dm-line"><span class="dm-face"><Avatar pubkey={m.from} size={28} load={followsPk(m.from)} /></span>{bubble}</div>
          )
        })}
        <div ref={end} class="dm-end" />
      </div>
      {!note && !isBlocked && (
        <form class={`dm-compose${dragging ? " dragging" : ""}${lift != null ? " kb" : ""}`} style={lift != null ? `--kb-lift: ${lift}px` : undefined} onSubmit={send}
          onDragOver={e => { if ([...(e.dataTransfer?.items ?? [])].some(i => i.kind === "file")) { e.preventDefault(); setDragging(true) } }}
          onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget)) setDragging(false) }}
          onDrop={e => { e.preventDefault(); setDragging(false); attach(e.dataTransfer?.files) }}>
          {status && <div class="status-line error" role="status">{status}</div>}
          {photo && (
            <div class="dm-attachment">
              {photo.video ? <video src={photo.preview} muted playsinline preload="metadata" aria-label="Video to send" /> : <img src={photo.preview} alt="Photo to send" />}
              <button type="button" class="dm-attachment-remove" onClick={clearPhoto} aria-label={photo.video ? "Remove video" : "Remove photo"}>×</button>
            </div>
          )}
          {replying && <DmReplyBar parent={replying} me={me} onCancel={() => { setReplying(null); field.current?.focus() }} />}
          {mentions.strip}
          <div class="dm-compose-row">
            <button type="button" class="small dm-photo-button" onClick={() => picker.current?.click()} disabled={preparing} aria-label="Attach photo or video">{preparing ? "Photo…" : "Photo"}</button>
            <input ref={picker} type="file" accept="image/*,video/*" hidden onChange={e => { attach(e.currentTarget.files); e.currentTarget.value = "" }} />
            <textarea ref={field} rows={1} value={text} onInput={e => { setText(e.currentTarget.value); mentions.track(e.currentTarget) }} placeholder="Message…" aria-label="Message"
              aria-autocomplete="list" aria-expanded={mentions.open} aria-controls={mentions.open ? "chat-mentions" : undefined} onClick={e => mentions.track(e.currentTarget)}
              onKeyDown={e => { if (mentions.keyDown(e)) return; if (e.key === "Escape" && replying) { e.preventDefault(); return setReplying(null) } if (sendsOnEnter(e, coarse())) { e.preventDefault(); e.currentTarget.form?.requestSubmit() } }}
              onPaste={e => {
                const files = [...(e.clipboardData?.files ?? [])]
                if (!files.some(isAttachable)) return
                if (!e.clipboardData.getData("text/plain")) e.preventDefault() // text copied with the image still pastes
                attach(files)
              }} />
            <button type="submit" class="primary small" disabled={preparing || (!text.trim() && !photo)}>Send</button>
          </div>
        </form>
      )}
    </main>
  )
}

/** Message bubbles, theirs and yours, while the inbox is read: the thread's shape before its words. */
const BubbleSkeletons = () => <>
  <span class="sr-only" role="status">Opening your messages…</span>
  {[["", 58], ["mine", 42], ["", 70], ["mine", 34]].map(([side, w], i) => <div key={i} class={`dm-bubble ${side} skeleton sk-bubble`} style={{ width: `${w}%` }} aria-hidden="true" />)}
</>
