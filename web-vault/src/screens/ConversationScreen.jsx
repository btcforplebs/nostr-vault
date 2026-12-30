// One conversation (iPhone DMThreadView): their messages on the left, the user's on the right, a field and Send at
// the bottom. Sending is NIP-17 through net/dms.js; the sent text shows at once. The + menu
// (components/GroupAttach.jsx, as in a group and on the phones) takes several photos and videos (picked, pasted or
// dropped), Vault items and a pasted photo; each goes as its own message after the text (net/dm-multi-send.js): a
// picked one cleaned, encrypted and uploaded first as a kind 15 (net/dm-file.js), a Vault item as its link.
import { useCallback, useEffect, useRef, useState } from "preact/hooks"
import { MessageName } from "../components/MessageName.jsx"
import { NoteText } from "../components/NoteText.jsx"
import { ago } from "../components/time.js"
import { useBlocks } from "../components/useBlocks.js"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { dmPrefill, dropFailed, getMessages, hasLegacy, sendMessage, sendFailure, sendRefusal, threadShown, warmDmRelays } from "../net/dms.js"
import { encryptedPhoto } from "../net/dm-file.js"
import { prepareVideo, isVideoFile } from "../net/dm-video.js"
import { dmSendPlan, sendDmBatch } from "../net/dm-multi-send.js"
import { GroupAttachButton, GroupAttachTray, GroupVaultPicker, clipboardPhotos, useGroupTray } from "../components/GroupAttach.jsx"
import { GroupReactorsSheet, useReactorTaps } from "../components/GroupReactorsSheet.jsx"
import { markRead } from "../net/dm-read.js"
import { dismissNip04Banner, nip04BannerDismissed } from "../net/nip04-banner.js"
import { lockedFileServers, mediaServers, uploadPhoto } from "../net/upload.js"
import { useMessages, SignerTrouble, AuthTrouble, OpenMore } from "./MessagesScreen.jsx"
import { useChatPages } from "../components/chat-pages.js"
import { DmOlder } from "../components/ChatOlder.jsx"
import { useOlder } from "./MessagesOlder.jsx"
import { ChatNewest } from "../components/ChatNewest.jsx"
import { canGoBack } from "../components/nav-depth.js"
import { withType } from "./compose/media-kind.js"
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
import { PlainRefBar } from "../components/PlainRefBar.jsx"
import { withoutReplyCode } from "../net/message-refs.js"
import { ChatFace } from "../components/ChatFace.jsx"
import { useDmTrust } from "../components/useDmTrust.js"
import { convInbox } from "../net/dm-trust.js"
import { useChatDraft } from "../components/useChatDraft.js"
import { chatDraftKey } from "../net/chat-drafts.js"
import { startUnsent } from "../net/dm-unsent.js"
import "../net/chat-unsent.js" // asks before a page with an unsent message is left

/** Return sends, as on the Mac app and every desktop chat; Shift or Option + Return is a new line. On a touch screen
 *  Return is a new line and Send is the button, as on the iPhone. Never mid-composition (an IME's Return picks a word). */
export const sendsOnEnter = (e, touch) => e.key === "Enter" && !e.shiftKey && !e.altKey && !e.isComposing && e.keyCode !== 229 && !touch
/** Back: to where you came from, or to Messages on a cold #/dm/ link (history.back() would leave the site, B10). */
export const backToMessages = (win = globalThis) => { if (canGoBack(win)) win.history.back(); else win.location.hash = "#/messages" }
/** The composer's distance from the layout viewport's bottom while a phone keyboard is up: the keyboard covers the
 *  bottom of the layout viewport, and `position: sticky` counts from there, so the box sat under it (B8). null: no
 *  keyboard (the stylesheet's offset above the tab bar applies). */
export const keyboardLift = (frame, layoutHeight) => frame ? Math.max(0, Math.round(layoutHeight - frame.top - frame.height)) : null
export const coarse = () => globalThis.matchMedia?.("(pointer: coarse)").matches ?? false
const fiveLines = el => { const cs = getComputedStyle(el); return parseFloat(cs.lineHeight || "20") * 5 + parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom) + 2 }

// A pasted image can come without a type; preparePhoto decides whether it's a drawable image.
const isImageFile = f => !f.type || /^image\//.test(f.type)
// A video goes locked too (net/dm-video.js).
const isAttachable = f => isImageFile(f) || isVideoFile(f)
// A pasted image with no type is named as a PNG so the tray (takeFiles) keeps it; preparePhoto still checks it draws.
const typed = files => [...(files ?? [])].map(withType).map(f => f.type ? f : new File([f], f.name || "pasted.png", { type: "image/png" }))

export function ConversationScreen({ ctx, peer }) {
  const { messages, note, trouble, retry, refresh, more, loaded, syncing } = useMessages(ctx)
  const { blocked } = useBlocks(ctx)
  const lift = keyboardLift(useKeyboardFrame(coarse()), globalThis.document?.documentElement.clientHeight ?? 0)
  // The half-written message, its photos and its reply outlive this screen (net/chat-drafts.js).
  const draft = useChatDraft(chatDraftKey(ctx.session.pubkey, "dm", peer))
  const { text, setText, replying, setReplying } = draft // `replying`: what the next send answers (net/dm-reply.js)
  const [status, setStatus] = useState("")
  // Unsent messages are kept, encrypted, for when the phone closes the tab; the last visit's are back in their boxes.
  useEffect(() => { if (!note) startUnsent(ctx) }, [note])
  // The NIP-04 banner's ✕, tapped once in this browser: hidden in every conversation (net/nip04-banner.js).
  const [legacyClosed, setLegacyClosed] = useState(nip04BannerDismissed)
  const closeLegacy = () => { dismissNip04Banner(); setLegacyClosed(true) }
  // Photos, videos and Vault items for the next send, in pick order (GroupAttach.jsx useGroupTray).
  const tray = useGroupTray(draft, setStatus)
  const preparing = tray.reading // a photo being redrawn: Send waits for it
  const [vaultPick, setVaultPick] = useState(false)
  const [dragging, setDragging] = useState(false)
  const end = useRef(null)
  const thread = useRef(null)
  // Who reacted (GroupReactorsSheet.jsx, Apple MessageReactorsSheet): a tap on a bubble's chips opens it.
  const [reactorsOf, setReactorsOf] = useState("")
  useReactorTaps(thread, useCallback(id => setReactorsOf(id), []))
  useEffect(() => setReactorsOf(""), [peer])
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
  // Not a request (net/dm-trust.js): an invoice here can offer Pay.
  const accepted = convInbox(peer, rows.some(m => m.from === me), useDmTrust(ctx), new Set([me]))
  const followsPk = pk => ctx.account.follows.includes(pk)
  // @ suggests the people in this conversation; a pick goes out as nostr:nprofile, never as a p tag (ChatMentions.jsx).
  const mentions = useChatMentions({ field, text, setText, members, me, follows: ctx.account.follows, blocked, tokens: draft.tokens, setTokens: draft.setTokens })
  // Hold a bubble to react, or to take your reaction back (dm-react.js); a failure says so under the box.
  const canReact = !note && !isBlocked
  const reactTo = (m, a) => (a.remove ? removeDmReaction(ctx, peer, a.remove) : sendDmReaction(ctx, peer, m, a.react, { custom: a.custom }))
    .catch(err => setStatus(sendFailure(err)))
  // Reactions in this conversation (kind 7 rumors, dms.js `reactions`), as chips on the message each names.
  const chipsOf = dmReactionsFor(getMessages().reactions, peer, { me, blocked })
  // Swipe a bubble left, or Reply in its hold bar: the next message answers it (an e tag, dms.js) until sent or ×.
  const startReply = m => { setReplying(m); field.current?.focus() }

  // A link may start the box with a message (DMThreadView initialMessage): typed in after what's there, never sent until Send.
  useEffect(() => { const { text: t, hash } = dmPrefill(); if (t) { setText(cur => (!cur.trim() || cur === t ? t : `${cur}\n${t}`)); history.replaceState(history.state, "", hash) } }, [])
  useEffect(() => { fetchProfiles(ctx.vault, members, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {}) }, [peer])
  // Their DM relays and mine, looked up now so the first Send goes straight out.
  useEffect(() => { if (!note) warmDmRelays(ctx, peer) }, [peer, note])
  // A page at a time, from the newest up (chat-pages.js). To the bottom only while you are there or just sent; reading
  // older ones, nothing moves you (chat-scroll.js, A3).
  // Scrolled up past what this browser has read, the inbox relays are asked for older ones (net/dm-older.js).
  const older = useOlder(ctx, { count: rows.length, loaded: loaded && !syncing && !note })
  const pages = useChatPages({ end, thread, rows, me, key: peer, older: { auto: older.auto, whenUp: true, load: older.load } })
  // What's on screen is read: on opening, and as messages land while the tab is in front (DMThreadView markAsRead).
  useEffect(() => {
    const read = () => { if (document.visibilityState !== "hidden" && !isBlocked) markRead(me, rows) }
    read()
    document.addEventListener("visibilitychange", read)
    return () => document.removeEventListener("visibilitychange", read)
  }, [peer, rows.length, isBlocked])

  const attach = files => { if (preparing) return; setStatus(""); tray.addFiles(typed(files)) }
  const pastePhoto = async () => { const c = await clipboardPhotos(); if (c.why) setStatus(c.why); else attach(c.files) }
  // A picked item locked and uploaded (dm-file.js); a video loses its location first (dm-video.js), a photo was
  // already redrawn without its metadata when it went in the tray.
  const lockFile = async item => encryptedPhoto(item.video ? await prepareVideo(item.file) : item.file,
    { upload: async f => uploadPhoto(f, { ctx, servers: lockedFileServers(await mediaServers(ctx)), raw: true }) })
  const reactorsChips = reactorsOf ? chipsOf(rows.find(m => m.id === reactorsOf)?.rid) : []

  const send = async e => {
    e.preventDefault()
    // Each @Name picked from the list goes out as nostr:nprofile… (no p tag in a DM).
    const t = mentions.resolve(text.trim()).content
    const items = tray.items
    if ((!t && !items.length) || preparing) return
    // A secret key never goes out, and the box keeps it so it can be taken out (net/secret-key-leak.js).
    if (containsSecretKey(t)) return setStatus(SECRET_KEY_BLOCKED)
    const refused = sendRefusal(ctx, peer, t)
    if (refused) return setStatus(sendFailure(refused))
    // As on the iPhone: the box clears and the bubble shows at once ("Sending…"); the next message can be typed and
    // sent straight away. A send that fails stays in the thread as "Not sent" with Try again (net/dms.js).
    const replyTo = replying?.rid ?? null
    // The tray empties now (the bubbles say "(photo)" / "(video)"; the files stay with the sends).
    setText(""); setStatus(""); mentions.clear(); setReplying(null); tray.clear(); draft.put({ status: "" })
    field.current?.focus()
    draft.put(d => ({ waiting: d.waiting + 1 }))
    const failed = await sendDmBatch(dmSendPlan(t, items), { replyTo, lockFile, send: (words, opts) => sendMessage(ctx, peer, words, opts) }).finally(() => draft.put(d => ({ waiting: d.waiting - 1 })))
    if (failed.length) setStatus(sendFailure(failed[0]))
  }

  // The signer stopped opening messages: said by the message box, as a chat opens at its newest message, far from its top.
  const stuck = !!trouble && !note && !isBlocked
  return (
    <main class="screen dm-screen">
      <header class="screen-head">
        <button class="small" onClick={() => backToMessages()}>Back</button>
        <h2 class="dm-title"><PeerFace id={peer} size={24} follows={ctx.account.follows} /><PeerName id={peer} /></h2>
        {!room && <a class="small button" href={`#/profile/${peer}`}>Profile</a>}
      </header>
      {room && <nav class="dm-members" aria-label="People in this conversation">{members.map(pk => <a key={pk} href={`#/profile/${pk}`}><MessageName pubkey={pk} /></a>)}</nav>}
      {note && <div class="status-line">Your messages can't be read here ({note}).</div>}
      {!stuck && <SignerTrouble trouble={trouble} retry={retry} />}
      <AuthTrouble refresh={refresh} />
      {!stuck && <OpenMore ctx={ctx} more={more} />}
      {hasLegacy(rows) && !legacyClosed && <div class="status-line dm-legacy-note" role="note">
        <span>Some messages use NIP-04 (legacy encryption). New messages default to NIP-17.</span>
        <button type="button" class="dm-legacy-close" aria-label="Dismiss" onClick={closeLegacy}>✕</button>
      </div>}
      {isBlocked && <div class="status-line">{room ? "You blocked everyone else here, so their messages are hidden and you can't message them." : "You blocked this person, so their messages are hidden here and you can't message them."}</div>}
      <div class="dm-thread" ref={thread}>
        {!rows.length && !note && (loaded ? <p class="empty">Start a conversation</p> : <BubbleSkeletons />)}
        {rows.length > 0 && !note && <DmOlder atTop={pages.atTop} older={older} loaded={loaded && !syncing} />}
        {pages.shown.map(m => {
          const bubble = (
          <ReactBubble key={m.from === me ? m.id : undefined} dataId={m.from === me ? m.id : undefined} class={`dm-bubble${m.from === me ? " mine" : ""}${m.pending ? " pending" : ""}${m.failed ? " failed" : ""}`}
            ctx={ctx} chips={chipsOf(m.rid)} mine={m.from === me} load={from => from.every(pk => pk === me || followsPk(pk))}
            react={m.rid && !m.pending && !m.failed && canReact ? a => reactTo(m, a) : null}
            onReply={m.rid && !m.pending && !m.failed && canReact ? () => startReply(m) : null} copyText={m.content}>
            {/* depth={1} stops DM text building quote cards, which would query relays the sender names and write
                into /feed; dm keeps video links as links and names only people already in memory (no profile fetch), and a stranger’s
                images wait for a tap. */}
            {room && m.from !== me && <span class="dm-sender"><MessageName pubkey={m.from} /></span>}
            {m.replyTo && <DmReplyQuote parent={parentIn(rows, m.replyTo)} me={me} show={pages.show} />}
            <NoteText content={withoutReplyCode(m.content, m.replyTo)} tags={m.emoji} depth={1} dm images={m.from === me || followsPk(m.from)} pay={accepted} />
            {m.failed
              ? <span class="dm-meta dm-failed" role="alert">Not sent<MissedNames missed={m.missed} /> · <button type="button" class="link" onClick={() => m.resend().catch(err => setStatus(sendFailure(err)))}>Try again</button> · <button type="button" class="link" onClick={() => dropFailed(m.id)}>Remove</button></span>
              : <span class="dm-meta">{m.pending ? "Sending…" : ago(m.at)}{m.legacy ? " · NIP-04" : ""}</span>}
          </ReactBubble>
          )
          // Their messages carry their face at the bubble's foot (DMThreadView's 28 pt avatar). A stranger's picture
          // still waits (`follows`): drawn here it would tell their server you opened the conversation.
          return m.from === me ? bubble : (
            <div key={m.id} data-id={m.id} class="dm-line"><ChatFace pubkey={m.from} load={followsPk(m.from)} />{bubble}</div>
          )
        })}
        <div ref={end} class="dm-end" />
      </div>
      {!note && !isBlocked && (
        <form class={`dm-compose${dragging ? " dragging" : ""}${lift != null ? " kb" : ""}`} style={lift != null ? `--kb-lift: ${lift}px` : undefined} onSubmit={send}
          onDragOver={e => { if ([...(e.dataTransfer?.items ?? [])].some(i => i.kind === "file")) { e.preventDefault(); setDragging(true) } }}
          onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget)) setDragging(false) }}
          onDrop={e => { e.preventDefault(); setDragging(false); attach(e.dataTransfer?.files) }}>
          <ChatNewest pages={pages} />
          {stuck && <><SignerTrouble trouble={trouble} retry={retry} /><OpenMore ctx={ctx} more={more} /></>}
          {(status || draft.status) && <div class="status-line error" role="status">{status || draft.status}</div>}
          <GroupAttachTray items={tray.items} busy={false} onRemove={tray.remove} />
          {replying && <DmReplyBar parent={replying} me={me} onCancel={() => { setReplying(null); field.current?.focus() }} />}
          {mentions.strip}
          <PlainRefBar text={text} setText={setText} field={field} />
          <div class="dm-compose-row">
            <GroupAttachButton disabled={preparing} room={tray.room} picker={picker} onFiles={attach} onVault={() => setVaultPick(true)} onPaste={pastePhoto} />
            <textarea ref={field} rows={1} value={text} onInput={e => { setText(e.currentTarget.value); if (!e.currentTarget.value) draft.put({ status: "" }); mentions.track(e.currentTarget) }} placeholder="Message…" aria-label="Message"
              aria-autocomplete="list" aria-expanded={mentions.open} aria-controls={mentions.open ? "chat-mentions" : undefined} onClick={e => mentions.track(e.currentTarget)}
              onKeyDown={e => { if (mentions.keyDown(e)) return; if (e.key === "Escape" && replying) { e.preventDefault(); return setReplying(null) } if (sendsOnEnter(e, coarse())) { e.preventDefault(); e.currentTarget.form?.requestSubmit() } }}
              onPaste={e => {
                const files = [...(e.clipboardData?.files ?? [])]
                if (!files.some(isAttachable)) return
                if (!e.clipboardData.getData("text/plain")) e.preventDefault() // text copied with the image still pastes
                attach(files)
              }} />
            <button type="submit" class="primary small" disabled={preparing || (!text.trim() && !tray.items.length)}>{preparing ? "Reading…" : "Send"}</button>
          </div>
        </form>
      )}
      {(note || isBlocked) && <ChatNewest pages={pages} bare />}
      {vaultPick && <GroupVaultPicker ctx={ctx} room={tray.room} onFailed={setStatus} onPick={b => { setVaultPick(false); tray.addHosted(b) }}
        onDevice={() => { setVaultPick(false); picker.current?.click() }} onClose={() => setVaultPick(false)} />}
      {reactorsOf && <GroupReactorsSheet ctx={ctx} chips={reactorsChips} me={me} follows={new Set(ctx.account.follows)}
        load={from => from.every(pk => pk === me || followsPk(pk))} onClose={() => setReactorsOf("")} />}
    </main>
  )
}

/** Message bubbles, theirs and yours, while the inbox is read: the thread's shape before its words. */
const BubbleSkeletons = () => <>
  <span class="sr-only" role="status">Opening your messages…</span>
  {[["", 58], ["mine", 42], ["", 70], ["mine", 34]].map(([side, w], i) => <div key={i} class={`dm-bubble ${side} skeleton sk-bubble`} style={{ width: `${w}%` }} aria-hidden="true" />)}
</>
