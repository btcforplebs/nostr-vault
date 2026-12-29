// Desktop shortcuts (design §3, choice C1): single keys, off while typing, so nothing the browser owns (⌘1–9, ⌘N,
// ⌘F, ⌘W) is taken. "g" then a letter goes to a screen. ⌘/Ctrl+Enter sends from a text field.

export const GO = { f: "feed", p: "profile", w: "wot", v: "vault", m: "messages", ",": "settings" }

const SINGLE = {
  j: "next", k: "prev", Enter: "open", o: "open", Escape: "close", "/": "search",
  n: "compose", c: "compose", r: "reply", l: "like", z: "zap", "]": "foldSpace", "?": "help",
}

/** The list shown in the shortcuts sheet, in its order: [keys, what it does]. */
export const SHEET = [
  ["j / k", "Next / previous row"], ["Enter / o", "Open"], ["Esc", "Close a dialog, then the open page"],
  ["/", "Search (on WoT)"], ["n / c", "New Post"], ["r", "Reply"], ["l", "Like"], ["z", "Zap"],
  ["g f · g p", "Feed · Profile"], ["g w · g v · g m · g ,", "WoT · Vault · Messages · Settings"],
  ["]", "Fold Your space"], ["⌘/Ctrl Enter", "Send (compose and messages)"], ["?", "This list"],
]

/** One key press -> { cmd, arg? } | { pending: "g" } | null.
 *  `typing`: focus is in a text field. `pending`: "g" was pressed just before. */
export function keyCommand({ key, metaKey = false, ctrlKey = false, altKey = false, typing = false, pending = null }) {
  if ((metaKey || ctrlKey) && key === "Enter") return typing ? { cmd: "send" } : null
  if (metaKey || ctrlKey || altKey) return null
  if (key === "Escape") return { cmd: "close" }
  if (typing) return null
  if (pending === "g") return GO[key] ? { cmd: "go", arg: GO[key] } : null
  if (key === "g") return { pending: "g" }
  return SINGLE[key] ? { cmd: SINGLE[key] } : null
}

/** What is drawn over the page and owns the keys while it's open: a photo or video full screen, a menu, a sheet. */
export const OVERLAY = "dialog[open], .lightbox, .dash-sheet, .ctx-menu, .side-pop, .vault-menu-list, .more-menu, .zap-picker, #mention-picker"
/** What ⌘↩ presses in a box with no form: the composer's Post, else the screen's main button. */
export const SEND_BUTTON = "button.compose-post:not(:disabled), button.primary:not(:disabled)"
