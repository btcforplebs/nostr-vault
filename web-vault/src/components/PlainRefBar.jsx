// Under the text being written, while it holds a post's code without "nostr:" (nevent, note, naddr): Show the post puts
// "nostr:" in front of it, Keep as a link leaves it and puts the bar away. No choice is a link too, and nothing here
// holds up Post or Send. One code at a time, named when there are several. For posts, replies and messages; the same bar and words in every app.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { plainPosts, showPost } from "../net/message-refs.js"
import { shortCode } from "../net/plain-post.js"

/** `text` / `setText`: the box's; `field`: a ref to its textarea, which keeps the cursor and the keyboard. */
export function PlainRefBar({ text, setText, field }) {
  const [kept, setKept] = useState([]) // codes to leave as links, while they are in the text
  const codes = plainPosts(text), key = codes.join()
  useEffect(() => setKept(k => (k.every(c => codes.includes(c)) ? k : k.filter(c => codes.includes(c)))), [key])
  // After Show the post the cursor is where it was in the words: a value set from code throws it to the end.
  const caret = useRef(null)
  useLayoutEffect(() => {
    const at = caret.current, el = field?.current
    caret.current = null
    if (at && el) { el.focus(); el.setSelectionRange(...at) }
  }, [text])
  const open = codes.filter(c => !kept.includes(c)), code = open[0]
  if (!code) return null
  const show = () => {
    const el = field?.current
    caret.current = el ? [el.selectionStart, el.selectionEnd].map(n => showPost(text.slice(0, n), code).length) : null
    setText(showPost(text, code))
  }
  const keep = () => { setKept(k => [...k, code]); field?.current?.focus() }
  const hold = e => e.preventDefault() // a tap leaves the cursor in the text, so a phone's keyboard stays up
  return (
    <div class="plain-ref-bar" role="group" aria-label={`Link ${shortCode(code)}`} onMouseDown={hold}>
      {open.length > 1 && <span class="plain-ref-code">{shortCode(code)}</span>}
      <button type="button" class="small" onClick={show}>Show the post</button>
      <button type="button" class="small" onClick={keep}>Keep as a link</button>
    </div>
  )
}
