// The feed's row for a note hidden only by a muted word (net/word-hidden.js): "Hidden: muted word" with Show, then the
// note itself once Show is clicked. Anything else the mute list hides never reaches here (net/feed-gate.js drops it).
import { useEffect, useState } from "preact/hooks"
import { HiddenPost } from "./HiddenPost.jsx"
import { useBlocked } from "./QuotedNote.jsx"
import { hiddenOnlyByWord, onWordShown, showWordHidden, wasShown } from "../net/word-hidden.js"

/** `children` (the note's card or line), or the slim row while `event` is hidden only by a muted word. */
export function WordHidden({ event, class: cls = "", children }) {
  const blocked = useBlocked()
  const [, redraw] = useState(0)
  const hidden = hiddenOnlyByWord(event, blocked) && !wasShown(event.id)
  useEffect(() => (hidden ? onWordShown(id => { if (id === event.id) redraw(n => n + 1) }) : undefined), [hidden, event.id])
  return hidden ? <HiddenPost why="word" class={`word-hidden ${cls}`.trim()} onShow={() => showWordHidden(event.id)} /> : children
}
