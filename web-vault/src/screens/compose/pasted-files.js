// What a paste into the composer attaches: the photos, videos and audio on the clipboard, or nothing when it is words.
// Word, Excel and Numbers put a picture of the copied text beside the text itself: the text is what was copied.
import { isMedia, withType } from "./media-kind.js"

/** Text that only names the files (a file copied in Finder) or the picture's address isn't words. */
function isWords(text, files) {
  const lines = text.split(/[\r\n]+/).map(l => l.trim()).filter(Boolean)
  const names = new Set(files.map(f => f.name))
  if (lines.every(l => names.has(l) || names.has(l.split(/[\\/]/).pop()))) return false
  return !(lines.length === 1 && /^(https?|file|data):\S+$/i.test(lines[0]))
}

/** -> [File] to attach from a paste's `clipboardData`; empty: let the browser paste the text. */
export function pastedFiles(data) {
  const files = [...(data?.files ?? [])].map(withType).filter(isMedia)
  return files.length && isWords(data.getData?.("text/plain") ?? "", files) ? [] : files
}
