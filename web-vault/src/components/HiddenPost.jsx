// The line a hidden note leaves when another card pulls it in: a thread's root, a reply's parent, a quote. A muted
// one (word, hashtag, thread) can be shown with a tap, so a follow's reply still reads; a blocked person's can't
// (blocks.js hiddenWhy). Muted-words check 12-07 §4 items 1 and 2.
import { useState } from "preact/hooks"

const TEXT = {
  word: "Hidden: muted word",
  words: "Thread contains muted words", // the one row for a thread (net/muted-thread.js)
  hashtag: "Post hidden (muted hashtag)",
  thread: "Post hidden (muted thread)",
  blocked: "Post from someone you blocked",
}
const QUOTE_TEXT = { ...TEXT, word: "Quote hidden (muted word)", hashtag: "Quote hidden (muted hashtag)", thread: "Quote hidden (muted thread)", blocked: "Quote from someone you blocked" }

/** What the placeholder says for `why` ("word" | "hashtag" | "thread" | "blocked"); `quote` words it for a quote card. */
export const hiddenText = (why, { quote = false } = {}) => (quote ? QUOTE_TEXT : TEXT)[why] ?? TEXT.blocked

/** A repost card's line for the note it carries: a blocked person's, or muted (repostState "blocked" covers both). */
export const repostHiddenText = why => (why && why !== "blocked" ? hiddenText(why) : "Repost of someone you blocked")

/** `why` (hiddenWhy) or null, and whether a tap on Show let it through: a muted note shows once tapped, a blocked
 *  person's never. -> [why it is still hidden or null, show] */
export function useHidden(why) {
  const [shown, setShown] = useState(false)
  return [why && !(shown && why !== "blocked") ? why : null, () => setShown(true)]
}

/** The placeholder. `onShow`: the Show button's action, left out for a blocked person's note. */
export function HiddenPost({ why, onShow, quote = false, class: cls = "" }) {
  const show = e => { e.stopPropagation(); onShow?.() }
  return (
    <div class={`hidden-post muted ${cls}`.trim()} data-hidden={why} onClick={e => e.stopPropagation()}>
      <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M3 3l18 18M10.6 6.1A9.8 9.8 0 0 1 12 6c5 0 9 6 9 6a16 16 0 0 1-2.6 3.2M6.6 6.6C4.1 8.2 3 12 3 12s4 6 9 6c1.6 0 3-.4 4.3-1.1" /></svg>
      <span>{hiddenText(why, { quote })}</span>
      {onShow && why !== "blocked" && <button type="button" onClick={show}>Show</button>}
    </div>
  )
}

/** The one row for a thread's posts with muted words. */
export const MutedThreadRow = ({ onShow, class: cls = "" }) => <HiddenPost why="words" class={`word-hidden ${cls}`.trim()} onShow={onShow} />
