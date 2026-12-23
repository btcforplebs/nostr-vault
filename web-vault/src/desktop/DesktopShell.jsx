// The web Vault at 760px and up, two columns (Logen, 2026-11-02). Left: the app as on the iPhone, the sections in a bar
// on top and one page at a time below it (a note, conversation or person covers the list, ‹ Back returns). Right,
// from 1024px: "Your space", panels pinned beside whatever is open (space/SpaceDock.jsx). New Post is a dialog and
// replies are written under the open thread. Its pages are the napplets (plan NV_WEB_ONE_PLAN.md step 11): the Reader,
// Messages, WoT, Media, Settings and the Your space cards; keys, accounts, the wallet, the list editors, Emoji and
// someone else's full profile stay the app's own screens. The phone layout keeps today's screens.
// A build made with the desktop napplets off (NV for Linux, napplet/flag.js) keeps the phone's own screens here too,
// as the site did before step 11: every nappletsOn() below picks between the two.
import { useEffect, useRef, useState } from "preact/hooks"
import { markFeedShown } from "../net/feed-shown.js"
import { FeedScreen } from "../screens/FeedScreen.jsx"
import { SettingsScreen } from "../screens/SettingsScreen.jsx"
// Every other screen comes as its own chunk, when it is first shown (screens/lazy.jsx), the same wrappers the phone
// layout uses: the boot bundle carries the desktop layout and the Feed, not Compose's editors or the Vault's gallery.
import { composeHrefFor, composeRelaysNow } from "../net/relays-feed.js"
import { ComposeScreen, ProfileScreen, PersonScreen, NotificationsScreen, ThreadScreen, MessagesScreen, ConversationScreen, GroupChatScreen, VaultScreen, AccountsScreen, WalletScreen, WotScreen, BookmarksScreen, EmojiScreen, SongPublishScreen, PodcastShowScreen, PodcastEpisodeScreen, ReaderPane, WotPane, MessagesPane, SettingsPane } from "../screens/lazy-screens.js"
import { threadKey } from "../components/thread-tap.js"
import { drawsHere as settingsInNapplet } from "../napplet/settings-answer.js"
import { nappletsOn } from "../napplet/flag.js"
import { isPeerId } from "../net/dm-room.js"
import { readerOpenFor } from "../napplet/reader-intents.js"
import { NAPPLET_KEY_EVENT, READER_CMD_EVENT, ROW_CMDS } from "../napplet/napplet-keys.js"
import { compose } from "../net/actions.js"
import { parseHash, withParam, sideOf, SPLIT, FULL, WOT_FIND_HASH } from "./routes.js"
import { keyCommand, SHEET } from "./keys.js"
import { noteById } from "./noteIndex.js"
import { Sidebar } from "./Sidebar.jsx"
import { SplitPane } from "./SplitPane.jsx"
import { SpaceDock, useSpaceFolded } from "./space/SpaceDock.jsx"
import { LeftDock, useLeftShown } from "./space/LeftDock.jsx"
import { AddSheet } from "./space/AddSheet.jsx"
import { PANEL_NAMES } from "./space/CardColumn.jsx"
import { useLayout } from "./space/layout-store.js"
import { PeekCard } from "./PeekCard.jsx"
import { ContextMenu } from "./ContextMenu.jsx"
import { MagicPasteIcon } from "../components/MagicPasteIcon.jsx"
import "../styles/desktop.css"
import "../styles/vault-light.css"

const HEX = /^[0-9a-f]{64}$/
const LABEL = { feed: "Feed", profile: "Profile", vault: "Vault", messages: "Messages", notifications: "Notifications", settings: "Settings", wot: "WoT", relay: "Vault Mesh", devices: "Vault Mesh" }
const ROW = ".note, .dm-row, .person-row, .settings-row, .media-tile, .vault-thumb"
const OVERLAY = "dialog[open], .dash-sheet, .ctx-menu, .side-pop, .vault-menu-list, .more-menu, .zap-picker, #mention-picker"

/** `mode`: "single" | "rail" | "full". `hash` is the address shown; `lastList` the list screen Compose opened over. */
export function DesktopShell({ ctx, mode, hash, lastList }) {
  const me = ctx.session.pubkey
  const composing = parseHash(hash).route === "compose"
  // Compose is a dialog over the screen it was opened from, which stays as it was underneath.
  // An address that names no screen (a bare #/, right after sign-in) is the Feed, as on the phone.
  const parsed = parseHash(composing ? lastList || "#/feed" : hash)
  const space = mode !== "single" // Your space needs the room: from 1024px
  // An old #/apps link is + Add (below) where there are side columns; a narrow window has none, so it is the Feed.
  const known = SPLIT.has(parsed.route) || FULL.has(parsed.route) && (parsed.route !== "apps" || space)
  const view = known ? parsed : parseHash("#/feed")
  const [spaceFolded, setSpaceFolded] = useSpaceFolded(me)
  const [help, setHelp] = useState(false)
  // The side columns (plan NV_WEB_ONE_PLAN.md step 3): Edit in Your space edits both; the left one, under the menu,
  // only at full width and only once it has a card (or while editing). `adding`: the column + Add's sheet adds to.
  const canLeft = mode === "full"
  const [editing, setEditing] = useState(false)
  const [adding, setAdding] = useState(null)
  const [layout, change] = useLayout(me)
  const leftOn = useLeftShown(me, editing) && canLeft
  const edit = on => { setEditing(on); if (on && spaceFolded) setSpaceFolded(false) }
  // The Apps page is + Add now: an old #/apps link opens it (on the phone it is the Feed, main.jsx ROUTES).
  const toAdd = space && view.route === "apps"
  useEffect(() => {
    if (!toAdd) return
    history.replaceState(history.state, "", lastList || "#/feed")
    dispatchEvent(new HashChangeEvent("hashchange"))
    edit(true)
    setAdding("right")
  }, [toAdd])
  const other = view.route === "profile" && HEX.test(view.arg) && view.arg !== me
  const side = sideOf(view.route, other)
  const note = HEX.test(view.params.get("note") ?? "") ? view.params.get("note") : null
  const by = note && HEX.test(view.params.get("by") ?? "") ? view.params.get("by") : null // a repost's reposter
  const dm = isPeerId(view.params.get("dm")) ? view.params.get("dm") : null
  const group = view.params.get("group") || null // a group's chat beside Messages (groups W2)

  // The desktop's pages are the napplets (plan step 11). Your own profile (plan step 5) is the Feed's Reader opened to it,
  // so it is one frame. Someone else's stays the full profile (PersonScreen: Follow, Message, Zap, WoT, Share, every
  // tab), as the bug run chose.
  // With the napplets off (napplet/flag.js), all of these are the phone's own screens instead.
  const napplets = nappletsOn()
  // The Reader napplet is the Feed here and has no FeedScreen to say notes showed, so the new-account tour isn't held
  // for it (net/feed-shown.js, main.jsx).
  useEffect(() => { if (napplets) markFeedShown() }, [napplets])
  const mine = napplets && view.route === "profile" && !other
  // Bookmarks (plan step 6a, reader-bookmarks.js) and Notifications (6b, reader-notifications.js).
  const marks = napplets && view.route === "bookmarks"
  const notifs = napplets && view.route === "notifications"
  // And the Vault's list pages (plan step 8a, reader-vault.js). Media stays the Media napplet's page (VaultScreen).
  const vaultMode = view.route === "vault" ? (view.arg || null) : null
  const vaulting = napplets && view.route === "vault" && vaultMode !== "media"
  const inReader = view.route === "feed" || mine || marks || notifs || vaulting
  // The Reader (or, napplets off, the Feed screen) stays mounted once opened, so going back to it keeps the list and
  // where you were.
  const [kept, setKept] = useState({ feed: inReader })
  useEffect(() => { if (inReader && !kept.feed) setKept(was => ({ ...was, feed: true })) }, [inReader])
  // The screen a person was opened from names the crumb back to it.
  const from = useRef("wot")
  if (!other && LABEL[view.route]) from.current = view.route

  const closeDetail = () => {
    location.hash = withParam(withParam(withParam(composing ? lastList : hash, "note", null), "by", null), "dm", null)
  }
  const cameIn = useRef(false) // Compose reached by navigating here (Back closes it), not opened cold from a link
  useEffect(() => { if (!composing) cameIn.current = true }, [composing])
  const closeCompose = () => { if (cameIn.current) history.back(); else location.replace(lastList || "#/feed") }

  useShortcuts({ ctx, composing, closeCompose, closeDetail, hasDetail: !!(note || dm), help, setHelp,
    foldSpace: () => space && setSpaceFolded(!spaceFolded) })

  // The Reader's tapped note: its thread beside the list, as a classic row's (plan step 2).
  const openBeside = (id, by = null) => { location.hash = withParam(withParam(withParam(location.hash || "#/feed", "dm", null), "by", by), "note", id); return true }
  const listKey = other ? `person:${view.arg}` : inReader ? "feed" : view.route
  const readerOpen = mine ? { archetype: "profile", action: "open", payload: { pubkey: me } }
    : marks ? { archetype: "feed", action: "open", payload: { list: "bookmarks" } }
    : notifs ? { archetype: "feed", action: "open", payload: { list: "notifications" } }
    : vaulting ? { archetype: "feed", action: "open", payload: { list: "vault" } }
    : readerOpenFor("feed", "", hash)
  const list = (
    <>
      {kept.feed && <div class="desk-pane" hidden={listKey !== "feed"}>{napplets ? <ReaderPane ctx={ctx} open={readerOpen} notifications={notifs} vault={vaulting ? (vaultMode ?? true) : null} beside={openBeside} openId={note ?? ""} fullCompose /> : <FeedScreen ctx={ctx} />}</div>}
      {listKey !== "feed" && (
        <div class="desk-pane" key={listKey}>
          {other && <div class="desk-crumb"><button type="button" class="small" onClick={() => history.back()}>‹ {LABEL[from.current] ?? "Back"}</button></div>}
          {other ? <PersonScreen key={view.arg} ctx={ctx} pubkey={view.arg} />
            : view.route === "profile" ? <ProfileScreen ctx={ctx} />
            : view.route === "vault" ? <VaultScreen ctx={ctx} desk />
            : view.route === "messages" ? (napplets ? <MessagesPane ctx={ctx} open={dm} /> : <MessagesScreen ctx={ctx} />)
            : view.route === "notifications" ? <NotificationsScreen ctx={ctx} />
            : view.route === "bookmarks" ? <BookmarksScreen ctx={ctx} />
            : view.route === "emoji" ? <EmojiScreen ctx={ctx} />
            : null}
        </div>
      )}
    </>
  )

  // The Messages napplet shows a conversation itself (MessagesPane); a note opens beside the list in the Reader.
  // Napplets off: the conversation and the thread are the phone's screens, beside the list.
  // A group's chat: the phone's screen beside the list (the Messages napplet shows no groups yet: plan v2).
  const detail = view.route === "messages" ? (dm && !napplets ? <div class="desk-pane"><ConversationScreen key={dm} ctx={ctx} peer={dm} /></div>
    : group ? <div class="desk-pane"><GroupChatScreen key={group} ctx={ctx} groupKey={group} /></div> : null)
    : note ? <ThreadPane key={napplets ? "reader" : threadKey(note)} ctx={ctx} id={note} by={by} onClose={closeDetail} reader={napplets} /> : null

  const full = view.route === "wot" || view.route === "relay" || view.route === "devices"
  // Settings, Accounts and Wallet: one page across the main area, the phone's own screen with its ‹ Settings button.
  // The Settings list and its plain preference pages are the Settings napplet (plan step 10a).
  const page = view.route === "settings" && napplets && settingsInNapplet(view.arg) ? <SettingsPane key="settings-napplet" ctx={ctx} page={view.arg ?? ""} />
    : view.route === "settings" ? <SettingsScreen key={view.arg} ctx={ctx} page={view.arg} />
    : view.route === "accounts" ? <AccountsScreen ctx={ctx} />
    : view.route === "wallet" ? <WalletScreen />
    : view.route === "song" ? <SongPublishScreen ctx={ctx} />
    : view.route === "show" ? <PodcastShowScreen ctx={ctx} />
    : view.route === "episode" ? <PodcastEpisodeScreen ctx={ctx} />
    : null
  return (
    <div class={`desk ${mode}${space ? (spaceFolded ? " space folded" : " space") : ""}${leftOn ? " left-on" : ""}`}>
      <div class="desk-left">
      <Sidebar ctx={ctx} side={side} rail />
      {leftOn && <LeftDock ctx={ctx} editing={editing} onEdit={edit} onAdd={setAdding} />}
      <section class="desk-main">
        {view.route === "wot" ? <div class="desk-full">{napplets ? <WotPane ctx={ctx} nuke={/^#\/wot\/[0-9a-f]{64}\/nuke/.test(location.hash) ? view.arg : null} open={/^#\/wot\/[0-9a-f]{64}\/(web|nuke)/.test(location.hash) ? null : /^[0-9a-f]{64}$/.test(view.arg) ? view.arg : null} root={/^#\/wot\/[0-9a-f]{64}\/web/.test(location.hash) ? view.arg : null} /> : <WotScreen ctx={ctx} pubkey={/^[0-9a-f]{64}$/.test(view.arg) ? view.arg : undefined} />}</div>
          // The Settings napplet stays up from page to page (it draws the page in the address); other pages start fresh.
          : page ? <div class="desk-page" key={page.type === SettingsPane ? "settings-napplet" : view.path}>{page}</div>
          : full ? null /* Your devices: main.jsx keeps the devices page mounted and lays it over this area */
          : <SplitPane list={list} detail={detail} onBack={closeDetail} beside={napplets && view.route === "feed"} />}
        <Current note={note} dm={dm} />
      </section>
      </div>
      {space && <SpaceDock ctx={ctx} folded={spaceFolded} onFold={v => { setSpaceFolded(v); if (v) setEditing(false) }} editing={editing} onEdit={edit} onAdd={setAdding} canLeft={canLeft} />}
      {adding && space && <AddSheet ctx={ctx} layout={layout} change={change} side={adding} canLeft={canLeft} names={PANEL_NAMES} onClose={() => setAdding(null)} />}
      {composing && <ComposeDialog ctx={ctx} onClose={closeCompose} />}
      {help && <ShortcutSheet onClose={() => setHelp(false)} />}
      <PeekCard ctx={ctx} />
      <ContextMenu ctx={ctx} />
    </div>
  )
}

/** Marks the list row whose note or conversation is open, by attribute, so rows that load later are marked too. */
function Current({ note, dm }) {
  const rules = []
  if (note) rules.push(`.desk-list [data-note-id="${note}"]`)
  if (dm) rules.push(`.desk-list a.dm-row[href="#/dm/${dm}"]`)
  if (!rules.length) return null
  return <style>{`${rules.join(", ")} { background: var(--s2); border-color: var(--accent); box-shadow: inset 3px 0 0 var(--accent); }`}</style>
}

/** The open note's thread beside the list: the Reader napplet's own (its Reply opens Compose). `reader` false (napplets
 *  off): the phone's thread screen, with the reply box under it (design §4: the thread stays on screen while you type). */
function ThreadPane({ ctx, id, by, onClose, reader = true }) {
  return (
    <div class="desk-pane desk-thread">
      <header class="desk-detail-head">
        <b>Thread</b>
        <button type="button" class="desk-x" aria-label="Close the note (Esc)" title="Close (Esc)" onClick={onClose}>
          <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
        </button>
      </header>
      {reader ? <ReaderPane ctx={ctx} open={{ archetype: "note", action: "open", payload: { id, side: true, ...(by ? { by } : {}) } }} keys={false} fullCompose />
        : <ThreadScreen ctx={ctx} id={id} by={by} />}
      {!reader && !ctx.signer?.readOnly && <div class="desk-reply"><ComposeScreen key={id} ctx={ctx} fixed={{ mode: "reply", id }} inline /></div>}
    </div>
  )
}

/** New Post, Quote and the card's Reply button: a 600px dialog over the dimmed page. The draft outlives closing it. */
function ComposeDialog({ ctx, onClose }) {
  const box = useRef()
  useEffect(() => {
    const back = document.activeElement
    requestAnimationFrame(() => box.current?.querySelector("textarea")?.focus())
    return () => back?.focus?.()
  }, [])
  return (
    <div class="desk-compose-back" onPointerDown={e => { if (e.target === e.currentTarget) onClose() }}>
      <div class="desk-compose" role="dialog" aria-modal="true" aria-label="New Post" ref={box}>
        <button type="button" class="desk-x" aria-label="Close (Esc)" title="Close (Esc)" onClick={onClose}>
          <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
        </button>
        <ComposeScreen ctx={ctx} />
        <p class="muted small desk-compose-hint"><MagicPasteIcon size={14} style={{ verticalAlign: "-2px", marginRight: 4 }} />Drop or paste images · ⌘/Ctrl Enter posts</p>
      </div>
    </div>
  )
}

function ShortcutSheet({ onClose }) {
  const ref = useRef()
  useEffect(() => { ref.current?.showModal?.() }, [])
  return (
    <dialog ref={ref} class="mod-dialog desk-keys" aria-label="Keyboard shortcuts" onClose={onClose} onCancel={e => { e.preventDefault(); onClose() }}
      onClick={e => { if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <h3>Keyboard shortcuts</h3>
        <p class="muted small">Single keys, off while you type in a field.</p>
        <dl>
          {SHEET.map(([k, what]) => (
            <div key={k} class="desk-keys-row">
              <dt>{k.split(" ").map((p, i) => (p === "/" || p === "·") && k !== "/" ? <span key={i} class="muted"> {p} </span> : <kbd key={i}>{p}</kbd>)}</dt>
              <dd>{what}</dd>
            </div>
          ))}
        </dl>
        <div class="mod-row"><button type="button" onClick={onClose}>Done</button></div>
      </div>
    </dialog>
  )
}

const typingIn = el => !!el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName))

/** The visible list column's rows, outermost only (a quoted note inside a card isn't a row of its own). */
function listRows() {
  const pane = document.querySelector(".desk-list:not([hidden]) .desk-pane:not([hidden])")
  return pane ? [...pane.querySelectorAll(ROW)].filter(r => !r.parentElement.closest(".note") && r.getClientRects().length) : []
}

/** The Reader napplet is the list on screen (the switch on, its pane shown). */
const readerShown = () => !!document.querySelector(".desk-list:not([hidden]) .desk-pane:not([hidden]) .reader-host iframe")

function useShortcuts(o) {
  const ref = useRef(o)
  ref.current = o
  useEffect(() => {
    let pending = null, timer
    const selected = () => { const r = document.querySelector(".kbd-on"); return r?.isConnected && listRows().includes(r) ? r : null }
    const select = r => {
      document.querySelector(".kbd-on")?.classList.remove("kbd-on")
      r.classList.add("kbd-on")
      if (r.tabIndex < 0 && !/^(A|BUTTON)$/.test(r.tagName)) r.tabIndex = -1
      r.focus({ preventScroll: true })
      r.scrollIntoView({ block: "nearest" })
    }
    // The card a like or zap goes to: the selected row, or else the open thread's note.
    // Two lookups, not one selector list: a list matches in tree order, and the thread draws its root first, so an
    // open reply would hand a like or zap to the root's author.
    const card = () => selected()?.closest("[data-note-id]")
      ?? document.querySelector(".desk-thread [aria-current] [data-note-id]") ?? document.querySelector(".desk-thread [data-note-id]")
    const openRow = r => { if (r.matches("[data-note-id]") || r.tagName === "A") r.click() }
    const run = (c, e) => {
      const s = ref.current
      if (document.querySelector("dialog[open]")) return false // a block, report or shortcuts dialog has the keys
      // A menu, zap amount picker or mention list is open: it owns the keys (Escape closes it itself). A stray z
      // over the zap picker would otherwise pay the default amount.
      if (document.querySelector(OVERLAY)) return false
      switch (c.cmd) {
        case "close":
          if (s.composing) return s.closeCompose()
          if (typingIn(document.activeElement)) return document.activeElement.blur()
          if (s.hasDetail) return s.closeDetail()
          return false
        case "send": {
          const el = document.activeElement, form = el.closest("form")
          if (form) return form.requestSubmit()
          const btn = el.closest(".screen")?.querySelector("button.primary:not(:disabled)")
          return btn ? btn.click() : false
        }
      }
      if (s.composing) return false
      // The Reader napplet's pane has no rows the page can see: its row commands go to it (napplet-keys.js).
      if (ROW_CMDS.has(c.cmd) && !listRows().length && readerShown()) return void dispatchEvent(new CustomEvent(READER_CMD_EVENT, { detail: { cmd: c.cmd } }))
      switch (c.cmd) {
        case "next": case "prev": {
          const rows = listRows()
          if (!rows.length) return false
          const i = rows.indexOf(selected())
          const r = rows[i < 0 ? 0 : Math.max(0, Math.min(rows.length - 1, i + (c.cmd === "next" ? 1 : -1)))]
          select(r) // an open page covers the list, so there are no rows to move along until ‹ Back
          return
        }
        case "open": {
          const r = selected()
          if (!r || (document.activeElement !== r && document.activeElement !== document.body)) return false
          return openRow(r)
        }
        case "search": location.hash = WOT_FIND_HASH; return // the WoT page's global search (Search left, Logen 12-02)
        case "go": location.hash = `#/${c.arg}`; return
        case "compose": if (s.ctx.signer?.readOnly) return false; location.hash = composeHrefFor("note", composeRelaysNow()); return // the Relays feed's relays while it shows
        case "reply": {
          const box = document.querySelector(".desk-reply textarea")
          if (box && !selected()) return box.focus()
          const n = noteById(selected()?.closest("[data-note-id]")?.dataset.noteId)
          if (n && !s.ctx.signer?.readOnly) return compose("reply", n)
          return box ? box.focus() : false
        }
        case "like": { const b = card()?.querySelector(".note-action.like"); return b ? b.click() : false }
        case "zap": { const b = card()?.querySelector(".zap-button"); return b ? b.click() : false }
        case "foldSpace": return s.foldSpace()
        case "help": return s.setHelp(true)
      }
      return false
    }
    const onKey = e => {
      if (e.defaultPrevented || e.isComposing) return
      const c = keyCommand({ key: e.key, metaKey: e.metaKey, ctrlKey: e.ctrlKey, altKey: e.altKey, typing: typingIn(document.activeElement), pending })
      pending = null; clearTimeout(timer)
      if (!c) return
      if (c.pending) { pending = c.pending; timer = setTimeout(() => { pending = null }, 1200); return }
      if (run(c, e) !== false) e.preventDefault()
    }
    addEventListener("keydown", onKey)
    // A key pressed inside the Reader napplet's frame, passed over by its pane: the same map, the same commands.
    const onNappletKey = e => {
      const k = e.detail
      const c = keyCommand({ ...k, pending })
      pending = null; clearTimeout(timer)
      if (!c) return
      if (c.pending) { pending = c.pending; timer = setTimeout(() => { pending = null }, 1200); return }
      if (ROW_CMDS.has(c.cmd)) return void dispatchEvent(new CustomEvent(READER_CMD_EVENT, { detail: { cmd: c.cmd } }))
      run(c, null)
    }
    addEventListener(NAPPLET_KEY_EVENT, onNappletKey)
    return () => { removeEventListener("keydown", onKey); removeEventListener(NAPPLET_KEY_EVENT, onNappletKey); clearTimeout(timer) }
  }, [])
}
