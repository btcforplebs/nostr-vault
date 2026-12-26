// "Discard your changes?" for a form whose edits would be lost by leaving: ‹ Settings, the rail, the browser's
// Back, the form's own Cancel, or closing the tab (net/leave-guard.js; Media Servers asks its own way, with a Save).
import { useEffect, useRef, useState } from "preact/hooks"
import { guardLeave } from "../net/leave-guard.js"
import { Dialog } from "./Moderation.jsx"

/** `dirty`: there are edits to lose. `stays(hash)`: that address is still this form, so nothing is asked.
 *  `onDiscard()`: runs once Discard is chosen, whichever way out it was.
 *  -> { ask(leave): runs `leave` now, or after Discard; dialog: draw it } */
export function useLeaveDraft({ dirty, stays = () => false, title, note, onDiscard }) {
  const now = useRef({}); now.current = { dirty, stays }
  const left = useRef(false) // Discard was chosen: the way out isn't asked about again
  const guard = useRef(null)
  const [leaving, setLeaving] = useState(null) // { go }
  useEffect(() => {
    guard.current = guardLeave(globalThis, {
      isDirty: () => !left.current && now.current.dirty, stays: to => now.current.stays(hashOf(to)),
      ask: to => setLeaving({ go: () => guard.current.leave(to) }),
    })
    return () => guard.current.stop()
  }, [])
  // Nothing left to lose (it went out meanwhile): the question goes.
  useEffect(() => { if (!dirty) setLeaving(null) }, [dirty])
  const close = () => setLeaving(null)
  return {
    ask: go => (dirty ? setLeaving({ go }) : go()),
    dialog: leaving && (
      <Dialog label={title} onClose={close}>
        <h3>{title}</h3>
        <p class="muted small">{note}</p>
        <div class="mod-row">
          <button type="button" class="danger" onClick={() => { const { go } = leaving; left.current = true; onDiscard?.(); close(); go() }}>Discard Changes</button>
          <button type="button" autofocus onClick={close}>Keep Editing</button>
        </div>
      </Dialog>
    ),
  }
}
const hashOf = to => { const s = String(to ?? ""), i = s.indexOf("#"); return i < 0 ? "" : s.slice(i) }
