// Search's data (moved out of SearchScreen.jsx): the typed global search session, as the Search screen, the Web of
// Trust page's search and the desktop Reader's Search (napplet/ReaderSearchSource.jsx) all draw it.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { parseQuery, hashtagOf, startSearch, shapeResults, loadRecent, saveRecent, MIN_QUERY, NO_FILTER } from "../net/search.js"
import { fetchProfiles, getProfile, putProfile } from "../net/profiles.js"
import { rankCopyFor } from "../net/rank-copy-store.js"
import { useWot } from "../components/useWot.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { rememberNoteRef } from "../net/note-lookup.js"
import { visibleNotes, visiblePeople } from "../net/blocks.js"
import { useBlocks } from "../components/useBlocks.js"
import { ownPubkeys } from "../session.js"
import { othersMatching } from "../net/vault-other-accounts.js"
import { withoutOwnNotes } from "../net/own-notes.js"

const DEBOUNCE_MS = 300
const storage = () => globalThis.localStorage
const NONE_MINE = { count: 0, more: false }

/**
 * Search's data, as the screen draws it (and the desktop Reader's Search, napplet/reader-search.js): live results 300 ms
 * after the last key, a pasted profile shown at once, a pasted note opened, Return now. -> { text, setText, found,
 * sources, finished, slow, mine, filter, setFilter, recent, setRecent, submit(onProfile), clear, shown, blocked }. `localFor(text)` ->
 * pubkeys already on hand to show with the people the sources send (the WoT page's own web, WotSearch.jsx). `othersNotes`
 * leaves out notes by any account signed in here (the WoT page: your own are in the Vault's search, net/own-notes.js).
 */
export function useSearch(ctx, { localFor, othersNotes = false } = {}) {
  const [text, setText] = useState("")
  const [found, setFound] = useState(null) // null | { people: [pubkey], notes: [event], direct? } as the sources answered
  const [sources, setSources] = useState([]) // one chip per source: { id, label, state, count, reason }
  const [finished, setFinished] = useState(true)
  const [slow, setSlow] = useState(false) // two seconds in, for "Nothing found so far"
  const [mine, setMine] = useState(NONE_MINE) // your own notes that match: the Vault search's, offered from here
  const [filter, setFilter] = useState(NO_FILTER)
  const [recent, setRecent] = useState(() => loadRecent(storage()))
  const seq = useRef(0) // a slow answer to an older query must not replace a newer one
  const cancelSearch = useRef(null)
  const { blocked } = useBlocks(ctx)
  const wot = useWot(ctx)
  const own = useMemo(() => ownPubkeys(), [ctx.session.pubkey]) // "You" is every account added here (spec 1a)
  useEffect(() => () => cancelSearch.current?.(), [])
  const openNote = id => { location.hash = `#/thread/${id}` } // the thread screen fetches a note Haven lacks

  const stop = () => { cancelSearch.current?.(); cancelSearch.current = null; setSources([]); setFinished(true); setSlow(false); setMine(NONE_MINE) }
  const run = (input, n) => {
    const q = parseQuery(input)
    if (q.type !== "search" || q.text.length < MIN_QUERY) stop()
    if (q.type === "empty") { setFound(null); return }
    if (q.type === "profile") {
      setFound({ people: [q.pubkey], notes: [], direct: true })
      fetchProfiles(ctx.vault, [q.pubkey], uniq([...q.relays, ...ctx.account.relays.read, ...DEFAULT_RELAYS])).catch(() => {})
      return
    }
    if (q.type === "note") { setFound(null); rememberNoteRef(q.id, q); openNote(q.id); return } // its hints + author: note-lookup.js
    if (q.text.length < MIN_QUERY) { setFound(null); return }
    setRecent(saveRecent(storage(), q.text))
    cancelSearch.current?.()
    setFinished(false); setSlow(false); setMine(NONE_MINE) // the last query's results stay up until this one has some
    cancelSearch.current = startSearch(q.text, {
      vault: ctx.vault, me: ctx.session.pubkey, own: othersNotes ? [...own, ctx.session.pubkey] : [], alsoMine: othersNotes ? q => othersMatching(ctx.vault, ctx.session.pubkey, [...own], q) : null,
      onUpdate: snap => {
        if (n !== seq.current) return
        snap.people.forEach(putProfile)
        if (snap.people.length || snap.notes.length || snap.finished || snap.slow) setFound({ people: snap.people.map(ev => ev.pubkey), notes: snap.notes })
        setSources(snap.sources); setFinished(snap.finished); setSlow(snap.slow); setMine(snap.mine)
        if (snap.notes.length) fetchProfiles(ctx.vault, snap.notes.map(ev => ev.pubkey), ctx.account.relays.read).catch(() => {})
      },
    })
  }

  // Live: each keystroke restarts the wait; emptying the box clears at once.
  useEffect(() => {
    const n = ++seq.current
    if (!text.trim()) { stop(); setFound(null); return }
    const t = setTimeout(() => run(text, n), DEBOUNCE_MS)
    return () => clearTimeout(t)
  }, [text])

  // Return: no waiting. "#tag" opens its feed and a pasted profile opens it; anything else searches now.
  const submit = onProfile => {
    const tag = hashtagOf(text)
    if (tag) { location.hash = `#/feed?tag=${encodeURIComponent(tag)}`; return }
    const q = parseQuery(text)
    if (q.type === "profile") { onProfile?.(q.pubkey); return }
    run(text, ++seq.current)
  }
  const clear = () => { ++seq.current; stop(); setText(""); setFound(null) }

  // Names on hand show at once, before any source answers, and stay mixed in with what the sources send.
  const local = useMemo(() => localFor?.(text) ?? [], [text, localFor])
  const got = found ?? (local.length ? { people: [], notes: [] } : null)
  // A pasted npub still shows that profile, blocked or not: that is the way to find someone to unblock them.
  const shown = got && shapeResults({
    people: got.direct ? got.people : visiblePeople(uniq([...got.people, ...local]), blocked),
    notes: visibleNotes(othersNotes ? withoutOwnNotes(got.notes, [...own, ctx.session.pubkey]) : got.notes, blocked),
  }, text, { me: ctx.session.pubkey, follows: ctx.account.follows, wot, filter: got.direct ? NO_FILTER : filter, fold: !got.direct, profileOf: getProfile, rankCopy: rankCopyFor(ctx.session.pubkey), own })
  return { text, setText, found, sources, finished, slow, mine, filter, setFilter, recent, setRecent, submit, clear, shown, blocked }
}
