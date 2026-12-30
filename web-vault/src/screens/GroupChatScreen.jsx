// One group's chat (groups rebuild W2; Apple Views/Groups/GroupChatView.swift, A3 #2941): its kind 9 messages, oldest
// first, and the field to send one. A group you're not in, and one's own page (#/group/<key>/about), is GroupPage.jsx. Each message of yours shows Sending…, then sits in the chat once the
// relay took it, or says Not sent with the relay's reason, Try again and Remove (net/groups.js). Nothing is silent.
import { useCallback, useEffect, useRef, useState } from "preact/hooks"
import { MessageName } from "../components/MessageName.jsx"
import { ago } from "../components/time.js"
import { GroupFace, rowLine, useGroups } from "../components/GroupsSection.jsx"
import { GroupPage } from "./groups/GroupPage.jsx"
import { GroupRelayPage } from "./groups/GroupRelayPage.jsx"
import { openPageFromChat, takeVoiceJoin } from "./groups/group-page-nav.js"
import { groupAboutHash, placeOfKey } from "../net/group-page.js"
import { parseHash } from "../desktop/routes.js"
import { DeleteMessageButton } from "../components/GroupAdminTools.jsx"
import { isGroupAdmin } from "../net/group-admin.js"
import { GroupPresenceStrip, GroupVoiceJoin } from "../components/GroupVoiceBar.jsx"
import { activeRecently } from "../net/group-activity.js"
import { getProfile } from "../net/profiles.js"
import { STOPPED, boxAfterSend, sendGroupMedia } from "../net/group-photo.js"
import { GroupAttachButton, GroupAttachTray, GroupVaultPicker, clipboardPhotos, useGroupTray } from "../components/GroupAttach.jsx"
import { GroupMessageMedia } from "../components/GroupMessageMedia.jsx"
import { GroupReactorsSheet, useReactorTaps } from "../components/GroupReactorsSheet.jsx"
import { GroupVoiceRoom } from "./GroupVoiceRoom.jsx"
import { takeRoomOpen } from "../net/voice-minimise.js"
import { openVoiceInBrowser, voiceNeedsBrowser } from "../net/voice-handoff.js"
import { discardGroupMessage, reactInGroup, readGroupChat, removeGroupReaction, retryGroupMessage, sendGroupMessage } from "../net/groups.js"
import { groupHost, groupKey } from "../net/group-ref.js"
import { PlainRefBar } from "../components/PlainRefBar.jsx"
import { withoutReplyCode } from "../net/message-refs.js"
import { backToMessages, coarse, keyboardLift, sendsOnEnter } from "./ConversationScreen.jsx"
import { useKeyboardFrame } from "../components/keyboard-frame.js"
import { useChatDraft } from "../components/useChatDraft.js"
import { chatDraftKey, freePreviews, givenBack, tokensIn } from "../net/chat-drafts.js"
import "../net/chat-unsent.js" // asks before a page with an unsent message is left
import { showToast } from "../components/Toast.jsx"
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
import { ChatFace } from "../components/ChatFace.jsx"
import { useChatPages } from "../components/chat-pages.js"
import { ChatNewest } from "../components/ChatNewest.jsx"
import { ChatOlder } from "../components/ChatOlder.jsx"
import { groupOlder, loadOlderInGroup } from "../net/group-older.js"

/** At most this many members' names are loaded for a chat (a big group's 39002 can list thousands). */
export const MEMBER_NAMES_MAX = 300
/** Whose names a group chat loads: its members (39002), as a DM loads its room's members, so a member named in a
 *  message (NoteText KnownMention) and the @ list show a name. Senders first: they are the ones on screen. */
export function memberNamesWanted(st, max = MEMBER_NAMES_MAX) {
  const senders = (st?.messages ?? []).map(m => m.from).reverse()
  return uniq([...senders, ...(st?.members ?? []).map(m => m.pubkey)].filter(Boolean)).slice(0, max)
}

/** "wss://host'id" (net/group-ref.js groupKey) -> { relay, id }, or null. */
export const refOfKey = key => placeOfKey(key)?.ref ?? null

/** An invite's code riding on the group's address (#/group/<key>?code=…, or ?group=…&code=… beside Messages). */
export const inviteCodeOf = hash => (parseHash(hash).params.get("code") ?? "").trim().slice(0, 200)

/** The chat's rows: the group's messages, then yours the relay hasn't taken yet (sending or failed), oldest first. */
export function chatRows(st, outgoing, ref) {
  const k = groupKey(ref)
  const mine = outgoing.filter(o => groupKey(o.ref) === k)
    .map(o => ({ id: o.id, from: "", text: o.text, tags: o.tags ?? [], at: o.at, mine: true, state: o.state, reason: o.reason }))
  return [...(st?.messages ?? []), ...mine]
}

/** What a group's address shows: its chat, its page, or its relay's page. */
export function GroupChatScreen({ ctx, groupKey: key }) {
  const g = useGroups(), place = placeOfKey(key)
  if (!place) return <main class="screen"><p class="status-line error">That isn't a group address.</p></main>
  if (!place.ref.id) return <GroupRelayPage key={place.ref.relay} ctx={ctx} relay={place.ref.relay} g={g} /> // no group in it: the relay's page
  const at = groupKey(place.ref), inGroup = g.entries.some(e => groupKey(e.ref) === at)
  return place.about || !inGroup
    ? <GroupPage key={at} ctx={ctx} groupRef={place.ref} g={g} inGroup={inGroup} code={inviteCodeOf(location.hash)} />
    : <GroupChat key={at} ctx={ctx} groupKey={at} g={g} />
}

function GroupChat({ ctx, groupKey: key, g }) {
  const ref = refOfKey(key)
  const lift = keyboardLift(useKeyboardFrame(coarse()), globalThis.document?.documentElement.clientHeight ?? 0)
  // The half-written message, its photos, its reply and how its send ended outlive this screen (net/chat-drafts.js).
  const draft = useChatDraft(chatDraftKey(ctx.session.pubkey, "group", key))
  const { text, setText, replying, setReplying, status, uploading } = draft
  const setStatus = status => draft.put({ status })
  const here = useRef(true)
  useEffect(() => { here.current = true; return () => { here.current = false } }, [])
  // The voice room in place of the chat (group audio G5); opened at once when the mini bar's Back to room brought you.
  const [voiceJoin, setVoiceJoin] = useState(() => takeVoiceJoin(key)) // opened from Join (joins at once), here or on its page, not from the presence strip (idle)
  const [voice, setVoice] = useState(() => takeRoomOpen(key) || voiceJoin)
  // The Linux window can't join a voice room: Join opens the room in the browser, from the tap itself (net/voice-handoff.js).
  const openVoice = () => { if (voiceNeedsBrowser()) openVoiceInBrowser(ref); setVoiceJoin(true); setVoice(true) }
  const peekVoice = () => { setVoiceJoin(false); setVoice(true) }
  // Leaving the group's chat keeps its voice room live: the app-wide mini bar (GroupVoiceMiniBar.jsx) has its Mute,
  // Back to room and Leave (Apple #3288). Leaving the group itself (its page) leaves the room too.
  // "Active recently" is re-read each minute, so someone drops off when their 10 minutes pass.
  const [now, setNow] = useState(() => Math.floor(Date.now() / 1000))
  useEffect(() => { const t = setInterval(() => setNow(Math.floor(Date.now() / 1000)), 60_000); return () => clearInterval(t) }, [])
  const end = useRef(null)
  const picker = useRef(null)
  // Photos and videos ready to go with the next send, in one message (components/GroupAttach.jsx, Apple #3171).
  // `uploading`: { stage: "Uploading 2 of 3…", stop() } while they go up, here or since you were last in this chat.
  const tray = useGroupTray(draft, setStatus)
  const [vaultPick, setVaultPick] = useState(false)
  const busy = uploading || (tray.reading ? "reading" : "")
  // Who reacted to which message (GroupReactorsSheet.jsx, Apple #3167): a tap on a bubble's chips opens it.
  const thread = useRef(null)
  const [reactorsOf, setReactorsOf] = useState("")
  useReactorTaps(thread, useCallback(id => setReactorsOf(id), []))
  useEffect(() => setReactorsOf(""), [key])
  const field = useRef(null)
  // The message the next send replies to (net/group-reply.js): swipe a bubble left, or Reply in its hold bar. Until
  // sent or ×.
  const startReply = m => { setReplying(m); field.current?.focus() }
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
  // Opens at the newest page and stays at its end while you read it; scrolled up, older pages come in at the top and
  // nothing moves you (chat-pages.js). Past what is here the relay is asked, until it has nothing older.
  const older = groupOlder(ref)
  const loadOlder = opts => loadOlderInGroup(ref, opts)
  const pages = useChatPages({ end, thread, rows, me: ctx.session.pubkey, key, older: { auto: !older.busy && !older.failed && !older.done, load: loadOlder } })
  // Read up to the newest message while the chat is open: the Messages tabs' dot (MessagesTabs.jsx).
  const newest = st?.messages?.at(-1)?.at
  useEffect(() => { if (ref && newest) markGroupSeen(ctx.session.pubkey, groupKey(ref), newest) }, [key, newest])
  const wanted = memberNamesWanted(st)
  // @ suggests the group's people (members, and anyone who wrote here); a pick goes out as nostr:nprofile naming the
  // group's relay, and that person gets a p tag (ChatMentions.jsx).
  const mentions = useChatMentions({ field, text, setText, members: wanted, me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], blocked, hint: ref?.relay ?? "", tokens: draft.tokens, setTokens: draft.setTokens })
  useEffect(() => {
    if (!wanted.length || !ctx.vault) return
    fetchProfiles(ctx.vault, wanted, uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {})
  }, [key, wanted.join()])
  // The chat's history and reactions are read while this page is open (a group off screen reads only what's new).
  useEffect(() => (g.me ? readGroupChat(ref) : undefined), [key, g.me])

  const admin = g.canSign && isGroupAdmin(st, ctx.session.pubkey)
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

  // Picked, pasted or from the Vault: into the tray, photos redrawn without their metadata (net/dm-photo.js).
  const attach = files => { if (busy) return; setStatus(""); tray.addFiles(files) }
  const pastePhoto = async () => { const c = await clipboardPhotos(); if (c.why) setStatus(c.why); else attach(c.files) }

  const send = async e => {
    e.preventDefault()
    const typed = text.trim()
    const { content: t, pubkeys } = mentions.resolve(typed)
    const media = tray.items
    if ((!t && !media.length) || busy) return
    // The signers refuse it too (assertNoSecretKey); this says why instead of "Not signed."
    if (containsSecretKey(t)) return setStatus(SECRET_KEY_BLOCKED)
    setStatus("")
    if (media.length) {
      // Every item goes up first (Blossom; a group isn't encrypted, net/group-photo.js), then ONE message with each
      // link and an imeta per item. The box keeps the words, the tray and the reply until it's sent, so a failed upload
      // can go again; if any upload fails nothing is sent.
      const stopper = new AbortController(), stop = () => stopper.abort()
      draft.put({ uploading: { stage: "Uploading…", stop } })
      let why
      try { why = await sendGroupMedia(ctx, ref, t, media, { mentions: pubkeys, replyTo, signal: stopper.signal, onStage: s => draft.put({ uploading: s ? { stage: s, stop } : { stage: "Sending…" } }) }) }
      catch (err) { why = err?.message || "Couldn't upload that." }
      if (why) { draft.put({ uploading: null }); return refused(why) }
      // Words typed while it went up (a 100 MB video takes a while) stay in the box; only what was sent is cleared.
      draft.put(d => { const left = boxAfterSend(d.text, typed); return { uploading: null, text: left, tokens: tokensIn(d.tokens, left), items: d.items.filter(i => !media.includes(i)), replying: d.replying === replyTo ? null : d.replying } })
      freePreviews(media)
      return
    }
    // The next message can be typed while the signer is asked. A refusal gives the words and the reply back, ahead of it.
    const parent = replyTo
    draft.put(d => ({ text: "", replying: null, waiting: d.waiting + 1 }))
    let why
    try { why = await sendGroupMessage(t, ref, { mentions: pubkeys, replyTo: parent }) } catch (err) { why = err?.message || "Not sent." }
    draft.put(d => ({ waiting: d.waiting - 1, ...(why ? givenBack(d, { text: typed, replying: parent }) : { tokens: tokensIn(d.tokens, d.text) }) }))
    if (why) refused(why)
  }
  // Why a send ended with nothing sent: under the box, and as a pill too when this chat isn't on screen any more.
  const refused = why => {
    setStatus(why)
    if (!here.current && why !== STOPPED) showToast({ key: `group-send:${key}`, icon: "warn", tone: "error", seconds: 6, message: `Not sent to ${name}. Your message is still in the chat.` })
  }

  const about = e => { e.preventDefault(); openPageFromChat(ref) }
  return (
    <main class="screen dm-screen group-screen">
      <header class="screen-head">
        <button class="small group-back" onClick={() => backToMessages()}>Back</button>
        <h2 class="dm-title"><a class="group-title-link" href={groupAboutHash(ref)} onClick={about} aria-label={`About ${name}`}><GroupFace name={name} picture={st?.info?.picture} size={24} /><span class="group-name">{name}</span></a></h2>
        <span class="group-head-actions">
          {!voice && <GroupVoiceJoin st={st} groupRef={ref} canSign={g.canSign} onOpen={openVoice} />}
          <button type="button" class="small" onClick={about}>Info</button>
        </span>
      </header>
      {line.trouble && <div class="status-line error" role="alert">{line.text}</div>}
      {!voice && <GroupPresenceStrip st={st} groupRef={ref} active={active} onOpen={peekVoice} trust={{ me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], trusted, blocked, blocksLoaded }} name={name} nameOf={nameOf} />}
      {voice ? <GroupVoiceRoom ctx={ctx} groupRef={ref} name={name} autoJoin={voiceJoin} canSign={g.canSign} onClose={() => setVoice(false)} /> : <>
        <div class="dm-thread" ref={thread}>
          {!rows.length && <p class="empty">{st?.loaded ? "No messages yet" : `Loading ${groupHost(ref)}…`}</p>}
          {rows.length > 0 && <ChatOlder atTop={pages.atTop} older={older} load={loadOlder} />}
          {pages.shown.map(m => {
            const fold = folds.get(m.id)
            if (fold !== FOLDS.shown) return <GroupFoldedRow key={m.id} m={m} fold={fold} onReveal={() => setRevealed(r => new Set(r).add(m.id))} />
            // Revealed: text and media open together (Reveal was the tap); the picture of their face still waits.
            const open = m.mine || follows.has(m.from) || revealed.has(m.id)
            const parentId = groupReplyOf(m.tags)
            const parent = parentId ? byId.get(parentId) ?? null : null
            const bubble = (
              <ReactBubble key={m.mine ? m.id : undefined} dataId={m.id} class={`dm-bubble${m.mine ? " mine" : ""}${m.state === "sending" ? " pending" : ""}${m.state === "failed" ? " failed" : ""}`}
                ctx={ctx} chips={chipsOf(m.id)} mine={m.mine} load={from => from.every(pk => pk === ctx.session.pubkey || follows.has(pk))}
                react={!m.state && m.from && g.canSign ? a => reactTo(m, a) : null}
                onReply={!m.state && m.from && g.canSign ? () => startReply(m) : null} copyText={m.text}>
                {!m.mine && <span class="group-sender small"><MessageName pubkey={m.from} /></span>}
                {parentId && <GroupReplyQuote parent={parent} hidden={!!parent && folds.get(parent.id) !== FOLDS.shown} me={ctx.session.pubkey} show={pages.show} />}
                {/* depth={1} and dm: no quote cards that query other relays, and a stranger's images wait for a tap. */}
                <GroupMessageMedia text={withoutReplyCode(m.text, parentId)} open={open} tags={m.tags} />
                {m.state === "failed"
                  ? <span class="dm-meta dm-failed" role="alert">Not sent: {m.reason} · <button type="button" class="link" onClick={() => retryGroupMessage(m.id)}>Try again</button> · <button type="button" class="link" onClick={() => discardGroupMessage(m.id)}>Remove</button></span>
                  : <span class="dm-meta">{m.state === "sending" ? "Sending…" : ago(m.at)}{admin && !m.state && <> · <DeleteMessageButton groupRef={ref} id={m.id} /></>}</span>}
              </ReactBubble>
            )
            return m.mine ? bubble : (
              <div key={m.id} class="dm-line"><ChatFace pubkey={m.from} load={follows.has(m.from)} />{bubble}</div>
            )
          })}
          <div ref={end} class="dm-end" />
        </div>
        {g.canSign && (
          <form class={`dm-compose${lift != null ? " kb" : ""}`} style={lift != null ? `--kb-lift: ${lift}px` : undefined} onSubmit={send}>
            <ChatNewest pages={pages} />
            {status && <div class="status-line error" role="status">{status}</div>}
            <GroupAttachTray items={tray.items} busy={!!uploading} onRemove={tray.remove} />
            {uploading?.stop && <div class="status-line" role="status">{uploading.stage} <button type="button" class="link" onClick={uploading.stop}>Cancel</button></div>}
            {replyTo && <GroupReplyBar parent={replyTo} me={ctx.session.pubkey} onCancel={() => { setReplying(null); field.current?.focus() }} />}
            {mentions.strip}
            <PlainRefBar text={text} setText={setText} field={field} />
            <div class="dm-compose-row">
              <GroupAttachButton disabled={!!busy} room={tray.room} picker={picker} onFiles={attach} onVault={() => setVaultPick(true)} onPaste={pastePhoto} />
              <textarea ref={field} rows={1} value={text} onPaste={e => {
                const files = [...(e.clipboardData?.files ?? [])]
                if (!files.some(f => /^image\//.test(f.type))) return
                if (!e.clipboardData.getData("text/plain")) e.preventDefault()
                attach(files)
              }} onInput={e => { setText(e.currentTarget.value); mentions.track(e.currentTarget) }} placeholder={`Message ${name}…`} aria-label="Message"
                aria-autocomplete="list" aria-expanded={mentions.open} aria-controls={mentions.open ? "chat-mentions" : undefined} onClick={e => mentions.track(e.currentTarget)}
                onKeyDown={e => { if (mentions.keyDown(e)) return; if (e.key === "Escape" && replyTo) { e.preventDefault(); return setReplying(null) } if (sendsOnEnter(e, coarse())) { e.preventDefault(); e.currentTarget.form?.requestSubmit() } }} />
              <button type="submit" class="primary small" disabled={!!busy || (!text.trim() && !tray.items.length)}>{uploading?.stage || (busy === "reading" ? "Reading…" : "Send")}</button>
            </div>
          </form>
        )}
        {!g.canSign && <ChatNewest pages={pages} bare />}
        {vaultPick && <GroupVaultPicker ctx={ctx} room={tray.room} onFailed={setStatus} onPick={b => { setVaultPick(false); tray.addHosted(b) }}
          onDevice={() => { setVaultPick(false); picker.current?.click() }} onClose={() => setVaultPick(false)} />}
        {reactorsOf && <GroupReactorsSheet ctx={ctx} chips={chipsOf(reactorsOf)} me={ctx.session.pubkey} follows={follows}
          load={from => from.every(pk => pk === ctx.session.pubkey || follows.has(pk))} onClose={() => setReactorsOf("")} />}
        {!g.canSign && <p class="status-line muted small">This account can only read groups.</p>}
      </>}
    </main>
  )
}
