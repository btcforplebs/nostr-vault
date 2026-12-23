// Bookmarks in the Reader (plan NV_WEB_ONE_PLAN.md step 6a): the Reader draws your bookmarked notes as it draws any
// list; the shell reads the list (net/bookmarks.js, private part opened by your signer here, never in the frame) and
// the notes it names (net/bookmark-notes.js), and hands over the signed events only. Moving and removing one is the
// shell's: the note's ⋯ menu, or bookmarks/menu for one whose note wasn't found; a change comes to the Reader as inc nv.bookmarks.changed and it asks again.
//   napplet:bookmarks/list {} -> { data: { public: [event|null], private: [event|null], privateNote, missing } }, `missing`
//                                the entry (net/bookmark-entries.js) for each null, { public: [entry|null], private: … }
//   napplet:bookmarks/menu { entry } -> the shell's menu for that bookmark; only for one in the list now
// The Reader's only.
import { READER_DTAG as READER } from "./first-party-list.js"

export const BOOKMARKS_TOPIC = "nv.bookmarks.changed"

/** The answer from the list's state and the notes found: events whose signature checks, null where none (or a bad one). */
export function bookmarksAnswer(found, privateNote, verify) {
  const ok = ev => { try { return ev && verify(JSON.parse(JSON.stringify(ev))) ? ev : null } catch { return null } }
  const out = { public: found.public.map(ok), private: found.private.map(ok) }
  const missing = part => out[part].map((ev, i) => (ev ? null : found.entries?.[part]?.[i] ?? null))
  return { ...out, missing: { public: missing("public"), private: missing("private") }, privateNote: typeof privateNote === "string" ? privateNote.slice(0, 200) : "" }
}

/** `read()` -> { public: [event|null], private: [event|null], entries: { public, private }, privateNote };
 *  `onChange(cb)` -> off; `has(entry)`: it is a bookmark now; `onMenu(entry)` opens its menu. -> off() */
export function bookmarkIntents({ bus, me, read, verify, onChange, has = () => false, onMenu = () => {} }) {
  const off = bus.register({ id: "shell-bookmarks-list", title: "Bookmarks", archetype: "bookmarks", actions: ["list"], conventions: [], deliver: async (_, from) => {
    if (from?.dTag !== READER) return { ok: false, error: "the Reader's only" }
    const r = await read()
    return { ok: true, data: bookmarksAnswer(r, r.privateNote, verify) }
  } })
  const offMenu = bus.register({ id: "shell-bookmarks-menu", title: "Bookmark", archetype: "bookmarks", actions: ["menu"], conventions: [], deliver: (p, from) => {
    if (from?.dTag !== READER) return { ok: false, error: "the Reader's only" }
    if (typeof p?.entry !== "string" || !has(p.entry)) return { ok: false, error: "not one of your bookmarks" }
    onMenu(p.entry)
    return { ok: true }
  } })
  const offChange = onChange(() => bus.emit(me, BOOKMARKS_TOPIC, {}))
  return () => { off(); offMenu(); offChange() }
}
