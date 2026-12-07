// Text a "Post about this" hands the composer (a song's Share menu, readers/SongShareMenu.jsx): the new post opens with
// it, below anything already in the draft. Taken once, so a later New Post starts as it would have.
let seed = null

/** Open the composer for a new post starting with `text` (never posted for you). */
export function composeWith(text, go = h => { location.hash = h }) {
  seed = String(text ?? "").trim() || null
  go("#/compose")
}

/** The handed text, once. */
export function takeSeed() { const s = seed; seed = null; return s }

/** The draft's text with the seed under it. */
export const seeded = (draftText, s) => (!s ? draftText ?? "" : String(draftText ?? "").trim() ? `${String(draftText).trimEnd()}\n\n${s}` : s)
