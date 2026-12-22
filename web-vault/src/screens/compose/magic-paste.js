// The composer's Magic paste button (the iPhone's handlePasteFromClipboard): the photos, GIFs and videos on the
// clipboard, as files to attach. Pure apart from the clipboard it is handed, so node tests drive it.

export const NOTHING = "Nothing to paste. Copy a photo, GIF or video first."
export const NO_BUTTON_PASTE = "This browser can't paste from a button. Click in the text and press ⌘V or Ctrl+V."
const EXT = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/avif": "avif", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm" }

/** -> [File] from `clipboard` (navigator.clipboard). Throws with a sentence to show when there's nothing or no way. */
export async function pastedMedia(clipboard = globalThis.navigator?.clipboard) {
  if (typeof clipboard?.read !== "function") throw new Error(NO_BUTTON_PASTE)
  let items
  try { items = await clipboard.read() } catch (e) {
    if (e?.name === "NotAllowedError") throw new Error("The browser didn't allow the paste. Try again, or press ⌘V or Ctrl+V in the text.")
    throw new Error(NOTHING)
  }
  const files = []
  for (const item of items ?? []) {
    // A copied GIF usually comes as both image/gif and a PNG of its first frame: take the GIF.
    const type = ["image/gif", ...item.types.filter(t => /^(image|video)\//.test(t) && t !== "image/gif")].find(t => item.types.includes(t))
    if (!type) continue
    const blob = await item.getType(type)
    files.push(new File([blob], `pasted-${files.length + 1}.${EXT[type] ?? "bin"}`, { type }))
  }
  if (!files.length) throw new Error(NOTHING)
  return files
}
