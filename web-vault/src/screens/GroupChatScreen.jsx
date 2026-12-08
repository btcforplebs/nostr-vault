// One group's chat (groups rebuild W2; Apple Views/Groups/GroupChatView.swift, A3 #2941): its kind 9 messages, oldest
// first, the field to send one, and its info. Each message of yours shows Sending…, then sits in the chat once the
// relay took it, or says Not sent with the relay's reason, Try again and Remove (net/groups.js). Nothing is silent.
import { useEffect, useRef, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { NoteText } from "../components/NoteText.jsx"
import { ago } from "../components/time.js"
import { GroupFace, rowLine, useGroups } from "../components/GroupsSection.jsx"
import { GroupInfo } from "../components/GroupInfo.jsx"
import { GroupPreview } from "../components/GroupPreview.jsx"
import { parseHash } from "../desktop/routes.js"
import { DeleteMessageButton } from "../components/GroupAdminTools.jsx"
import { isGroupAdmin } from "../net/group-admin.js"
import { GroupPresenceStrip, GroupVoiceJoin } from "../components/GroupVoiceBar.jsx"
import { activeRecently } from "../net/group-activity.js"
import { getProfile } from "../net/profiles.js"
import { preparePhoto } from "../net/dm-photo.js"
import { sendGroupPhoto } from "../net/group-photo.js"
import { GroupVoiceRoom } from "./GroupVoiceRoom.jsx"
import { leaveVoiceRoomOf } from "../net/groups-voice.js"
import { takeRoomOpen } from "../net/voice-minimise.js"
import { openVoiceInBrowser, voiceNeedsBrowser } from "../net/voice-handoff.js"
import { discardGroupMessage, previewGroup, reactInGroup, removeGroupReaction, retryGroupMessage, sendGroupMessage } from "../net/groups.js"
import { groupHost, groupKey } from "../net/group-ref.js"
import { backToMessages } from "./ConversationScreen.jsx"
import { markGroupSeen } from "../components/MessagesTabs.jsx"
import { SECRET_KEY_BLOCKED, containsSecretKey } from "../net/secret-key-leak.js"
import { fetchProfiles } from "../net/profiles.js"
import { ReactBubble } from "../components/BubbleReact.jsx"
import { groupReactionsFor } from "../net/msg-reactions.js"
import { useChatMentions } from "../components/ChatMentions.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { useDmTrust } from "../components/useDmTrust.js"
import { FOLDS, splitGroupRows } from "../net/group-web-fold.js"
import { GroupFoldedRow } from "../components/GroupFoldedRow.jsx"
import { GroupReplyBar, GroupReplyQuote } from "../components/GroupReply.jsx"
import { groupReplyOf } from "../net/group-reply.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"

/** At most this many members' names are loaded for a chat (a big group's 39002 can list thousands). */
export const MEMBER_NAMES_MAX = 300
/** Whose names a group chat loads: its members (39002), as a DM loads its room's members, so a member named in a
 *  message (NoteText KnownMention) and the @ list show a name. Senders first: they are the ones on screen. */
export function memberNamesWanted(st, max = MEMBER_NAMES_MAX) {
  const senders = (st?.messages ?? []).map(m => m.from).reverse()
  return uniq([...senders, ...(st?.members ?? []).map(m => m.pubkey)].filter(Boolean)).slice(0, max)
}

/** "wss://host'id" (net/group-ref.js groupKey) -> { relay, id }, or null. */
export function refOfKey(key) {
  const i = String(key ?? "").lastIndexOf("'")
  return i > 0 ? { relay: key.slice(0, i), id: key.slice(i + 1) } : null
}

/** An invite's code riding on the group's address (#/group/<key>?code=…, or ?group=…&code=… beside Messages). */
export const inviteCodeOf = hash => (parseHash(hash).params.get("code") ?? "").trim().slice(0, 200)

/** The chat's rows: the group's messages, then yours the relay hasn't taken yet (sending or failed), oldest first. */
export function chatRows(st, outgoing, ref) {
  const k = groupKey(ref)
  const mine = outgoing.filter(o => groupKey(o.ref) === k)
    .map(o => ({ id: o.id, from: "", text: o.text, tags: o.tags ?? [], at: o.at, mine: true, state: o.state, reason: o.reason }))
  return [...(st?.messages ?? []), ...mine]
}

export function GroupChatScreen({ ctx, groupKey: key }) {
  const ref = refOfKey(key)
  const g = useGroups()
  const [text, setText] = useState("")
  const [status, setStatus] = useState("")
  const [info, setInfo] = useState(false)
  // The voice room in place of the chat (group audio G5); opened at once when the mini bar's Back to room brought you.
  const [voice, setVoice] = useState(() => takeRoomOpen(key))
  const [voiceJoin, setVoiceJoin] = useState(false) // opened from Join (joins at once), not from the presence strip (idle)
  // The Linux window has no WebRTC: Join opens the room in the browser, from the tap itself (net/voice-handoff.js).
  const openVoice = () => { if (voiceNeedsBrowser()) openVoiceInBrowser(ref); setVoiceJoin(true); setVoice(true) }
  const peekVoice = () => { setVoiceJoin(false); setVoice(true) }
  // Leaving the group's chat keeps its voice room live: the app-wide mini bar (GroupVoiceMiniBar.jsx) has its Mute,
  // Back to room and Leave (Apple #3288). Leaving the group itself (Info) leaves the room too.
  // "Active recently" is re-read each minute, so someone drops off when their 10 minutes pass.
  const [now, setNow] = useState(() => Math.floor(Date.now() / 1000))
  useEffect(() => { const t = setInterval(() => setNow(Math.floor(Date.now() / 1000)), 60_000); return () => clearInterval(t) }, [])
  const end = useRef(null)
  const picker = useRef(null)
  // A photo ready to go with the next send ({ file, preview }), and whether one is being read or uploaded now.
  const [photo, setPhoto] = useState(null)
  const [busy, setBusy] = useState("") // "" | "reading" | "uploading"
  const field = useRef(null)
  // The message the next send replies to (net/group-reply.js): swipe a bubble left, or Reply in its hold bar. Until
  // sent or ×; another chat drops it.
  const [replying, setReplying] = useState(null)
  const startReply = m => { setReplying(m); field.current?.focus() }
  useEffect(() => setReplying(null), [key])
  const { blocked, loaded } = useBlocks(ctx)
  const blocksLoaded = loaded === true // useBlocks gives no `loaded` before the account's list exists: that is not loaded
  // Messages from outside your web fold behind Reveal (net/group-web-fold.js), judged on the trust set Messages uses
  // (Follow Distance). What you reveal stays open while this chat is; another chat, or coming back, folds it again.
  const trusted = useDmTrust(ctx)
  const [revealed, setRevealed] = useState(() => new Set())
  useEffect(() => setRevealed(new Set()), [key])
  // A new block list (blocks.js replaces the Set whenever it changes) folds again what you had revealed.
  useEffect(() => setRevealed(new Set()), [blocked])
  const st = ref && g.groups.get(groupKey(ref))
  const rows = ref ? chatRows(st, g.outgoing, ref) : []
  const byId = new Map(rows.map(m => [m.id, m]))
  const folds = splitGroupRows(rows, { me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], trusted, blocked, blocksLoaded, revealed })
  // A parent folded again (a new block list) is no longer one to answer: its words would sit in the reply bar.
  const replyTo = replying && folds.get(replying.id) === FOLDS.shown ? replying : null
  useEffect(() => { end.current?.scrollIntoView?.({ block: "end" }) }, [rows.length])
  // Read up to the newest message while the chat is open: the Messages tabs' dot (MessagesTabs.jsx).
  const newest = st?.messages?.at(-1)?.at
  useEffect(() => { if (ref && newest) markGroupSeen(ctx.session.pubkey, groupKey(ref), newest) }, [key, newest])
  const wanted = memberNamesWanted(st)
  // @ suggests the group's people (members, and anyone who wrote here); a pick goes out as nostr:nprofile naming the
  // group's relay, and that person gets a p tag (ChatMentions.jsx).
  const mentions = useChatMentions({ field, text, setText, members: wanted, me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], blocked, hint: ref?.relay ?? "" })
  useEffect(() => {
    if (!wanted.length || !ctx.vault) return
    fetchProfiles(ctx.vault, wanted, uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {})
  }, [key, wanted.join()])
  const inGroup = !!ref && g.entries.some(e => groupKey(e.ref) === groupKey(ref))
  // Not in it: the group's details are read while this page is open (previewGroup signs and publishes nothing).
  useEffect(() => (ref && !inGroup && g.me ? previewGroup(ref) : undefined), [key, inGroup, g.me])
  if (!ref) return <main class="screen"><p class="status-line error">That isn't a group address.</p></main>

  const admin = inGroup && g.canSign && isGroupAdmin(st, ctx.session.pubkey)
  const name = st?.info?.name ?? g.entries.find(e => groupKey(e.ref) === groupKey(ref))?.name ?? ref.id
  const follows = new Set(ctx.account?.follows ?? [])
  const line = rowLine(g, { ref })
  // Who posted here in the last 10 minutes (net/group-activity.js), from the messages already loaded; nothing is sent.
  const active = activeRecently(st?.messages, { me: ctx.session.pubkey, now, blocked })
  const nameOf = pk => getProfile(pk)?.display_name || getProfile(pk)?.name || `${pk.slice(0, 8)}…`
  // Reactions on the chat's messages (kind 7, groups.js), as chips on the message each names.
  const chipsOf = groupReactionsFor(st?.reactions, { me: ctx.session.pubkey }, st?.reactionDeletes)
  // Hold a bubble to react, or take yours back (groups.js); a refusal says why under the box.
  const reactTo = async (m, a) => { const why = a.remove ? await removeGroupReaction(ref, a.remove) : await reactInGroup(ref, m, a.react, { custom: a.custom }); if (why) setStatus(why) }

  const clearPhoto = () => setPhoto(p => { if (p) URL.revokeObjectURL(p.preview); return null })
  useEffect(() => clearPhoto, [key])
  // A photo (picked or pasted), prepared as a DM photo is: redrawn without its metadata (net/dm-photo.js).
  const attach = async files => {
    const file = [...(files ?? [])].find(f => /^image\//.test(f?.type ?? ""))
    if (!file || busy) return
    setStatus(""); setBusy("reading")
    try { const ready = await preparePhoto(file); clearPhoto(); setPhoto({ file: ready, preview: URL.createObjectURL(ready) }) }
    catch (err) { setStatus(err?.message || "Couldn't read that photo.") } finally { setBusy("") }
  }

  const send = async e => {
    e.preventDefault()
    const typed = text.trim()
    const { content: t, pubkeys } = mentions.resolve(typed)
    if ((!t && !photo) || busy) return
    // The signers refuse it too (assertNoSecretKey); this says why instead of "Not signed."
    if (containsSecretKey(t)) return setStatus(SECRET_KEY_BLOCKED)
    setStatus("")
    if (photo) {
      // The photo goes up first (Blossom; a group isn't encrypted, net/group-photo.js), then the message with its link
      // and imeta. The box keeps both until it's up, so a failed upload can be sent again.
      setBusy("uploading")
      let why
      try { why = await sendGroupPhoto(ctx, ref, t, photo.file, { mentions: pubkeys, replyTo }) } catch (err) { why = err?.message || "Couldn't upload the photo." } finally { setBusy("") }
      if (why) return setStatus(why)
      setText(""); clearPhoto(); mentions.clear(); setReplying(null)
      return
    }
    // A refusal gives the words and the reply back.
    const parent = replyTo
    setText(""); setReplying(null)
    const why = await sendGroupMessage(t, ref, { mentions: pubkeys, replyTo: parent })
    if (why) { setStatus(why); setText(typed); setReplying(r => r ?? parent) } else mentions.clear()
  }

  return (
    <main class="screen dm-screen group-screen">
      <header class="screen-head">
        <button class="small group-back" onClick={() => backToMessages()}>Back</button>
        <h2 class="dm-title"><GroupFace name={name} picture={st?.info?.picture} size={24} /><span class="group-name">{name}</span></h2>
        {inGroup && <span class="group-head-actions">
          {!info && !voice && <GroupVoiceJoin st={st} groupRef={ref} canSign={g.canSign} onOpen={openVoice} />}
          <button type="button" class="small" aria-pressed={info} onClick={() => setInfo(!info)}>{info ? "Chat" : "Info"}</button>
        </span>}
      </header>
      {line.trouble && <div class="status-line error" role="alert">{line.text}</div>}
      {!inGroup ? <GroupPreview ctx={ctx} groupRef={ref} st={st} g={g} code={inviteCodeOf(location.hash)} /> : <>
      {!info && !voice && <GroupPresenceStrip st={st} groupRef={ref} active={active} onOpen={peekVoice} trust={{ me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], trusted, blocked, blocksLoaded }} name={name} nameOf={nameOf} />}
      {voice && !info ? <GroupVoiceRoom ctx={ctx} groupRef={ref} name={name} autoJoin={voiceJoin} canSign={g.canSign} onClose={() => setVoice(false)} /> : info ? <GroupInfo ctx={ctx} groupRef={ref} st={st} inGroup={inGroup} canSign={g.canSign} onLeft={() => { leaveVoiceRoomOf(ref); backToMessages() }} /> : <>
        <div class="dm-thread">
          {!rows.length && <p class="empty">{st?.loaded ? "No messages yet" : `Loading ${groupHost(ref)}…`}</p>}
          {rows.map(m => {
            const fold = folds.get(m.id)
            if (fold !== FOLDS.shown) return <GroupFoldedRow key={m.id} m={m} fold={fold} onReveal={() => setRevealed(r => new Set(r).add(m.id))} />
            // Revealed: text and media open together (Reveal was the tap); the picture of their face still waits.
            const open = m.mine || follows.has(m.from) || revealed.has(m.id)
            const parentId = groupReplyOf(m.tags)
            const parent = parentId ? byId.get(parentId) ?? null : null
            const bubble = (
              <ReactBubble key={m.mine ? m.id : undefined} dataId={m.id} class={`dm-bubble${m.mine ? " mine" : ""}${m.state === "sending" ? " pending" : ""}${m.state === "failed" ? " failed" : ""}`}
                ctx={ctx} chips={chipsOf(m.id)} mine={m.mine} load={from => from.every(pk => pk === ctx.session.pubkey || follows.has(pk))}
                react={!m.state && m.from && inGroup && g.canSign ? a => reactTo(m, a) : null}
                onReply={!m.state && m.from && inGroup && g.canSign ? () => startReply(m) : null}>
                {!m.mine && <span class="group-sender small"><AuthorName pubkey={m.from} /></span>}
                {parentId && <GroupReplyQuote parent={parent} hidden={!!parent && folds.get(parent.id) !== FOLDS.shown} me={ctx.session.pubkey} />}
                {/* depth={1} and dm: no quote cards that query other relays, and a stranger's images wait for a tap. */}
                <NoteText content={m.text} depth={1} dm images={open} />
                {m.state === "failed"
                  ? <span class="dm-meta dm-failed" role="alert">Not sent: {m.reason} · <button type="button" class="link" onClick={() => retryGroupMessage(m.id)}>Try again</button> · <button type="button" class="link" onClick={() => discardGroupMessage(m.id)}>Remove</button></span>
                  : <span class="dm-meta">{m.state === "sending" ? "Sending…" : ago(m.at)}{admin && !m.state && <> · <DeleteMessageButton groupRef={ref} id={m.id} /></>}</span>}
              </ReactBubble>
            )
            return m.mine ? bubble : (
              <div key={m.id} class="dm-line"><span class="dm-face"><Avatar pubkey={m.from} size={28} load={follows.has(m.from)} /></span>{bubble}</div>
            )
          })}
          <div ref={end} class="dm-end" />
        </div>
        {inGroup && g.canSign && (
          <form class="dm-compose" onSubmit={send}>
            {status && <div class="status-line error" role="status">{status}</div>}
            {photo && (
              <div class="dm-attachment">
                <img src={photo.preview} alt="Photo to send" />
                <button type="button" class="dm-attachment-remove" onClick={clearPhoto} disabled={busy === "uploading"} aria-label="Remove photo">×</button>
              </div>
            )}
            {replyTo && <GroupReplyBar parent={replyTo} me={ctx.session.pubkey} onCancel={() => { setReplying(null); field.current?.focus() }} />}
            {mentions.strip}
            <div class="dm-compose-row">
              <button type="button" class="small dm-photo-button" onClick={() => picker.current?.click()} disabled={!!busy} aria-label="Attach a photo">{busy === "reading" ? "Photo…" : "Photo"}</button>
              <input ref={picker} type="file" accept="image/*" hidden onChange={e => { attach(e.currentTarget.files); e.currentTarget.value = "" }} />
              <textarea ref={field} rows={1} value={text} onPaste={e => {
                const files = [...(e.clipboardData?.files ?? [])]
                if (!files.some(f => /^image\//.test(f.type))) return
                if (!e.clipboardData.getData("text/plain")) e.preventDefault()
                attach(files)
              }} onInput={e => { setText(e.currentTarget.value); mentions.track(e.currentTarget) }} placeholder={`Message ${name}…`} aria-label="Message"
                aria-autocomplete="list" aria-expanded={mentions.open} aria-controls={mentions.open ? "chat-mentions" : undefined} onClick={e => mentions.track(e.currentTarget)}
                onKeyDown={e => { if (mentions.keyDown(e)) return; if (e.key === "Escape" && replyTo) { e.preventDefault(); return setReplying(null) } if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); e.currentTarget.form?.requestSubmit() } }} />
              <button type="submit" class="primary small" disabled={!!busy || (!text.trim() && !photo)}>{busy === "uploading" ? "Sending…" : "Send"}</button>
            </div>
          </form>
        )}
        {inGroup && !g.canSign && <p class="status-line muted small">This account can only read groups.</p>}
      </>}
      </>}
    </main>
  )
}
