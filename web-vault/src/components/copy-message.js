// Copy in a message's hold bar (BubbleReact.jsx; Apple MessageReactionMenu "Copy", Android MessageReactMenu): the
// message's text to the clipboard, then a short "Copied" pill (Toast.jsx), or why it didn't.
import { showToast } from "./Toast.jsx"

/** -> true when the text went to the clipboard. `clip`/`toast` injectable for tests. */
export async function copyMessage(text, { clip = globalThis.navigator?.clipboard, toast = showToast } = {}) {
  try {
    if (!clip?.writeText) throw new Error("no clipboard")
    await clip.writeText(String(text ?? ""))
    toast({ key: "copy", message: "Copied", tone: "success", icon: "copy" })
    return true
  } catch {
    toast({ key: "copy", message: "Couldn't copy: this browser didn't allow it", tone: "error", icon: "warn" })
    return false
  }
}
