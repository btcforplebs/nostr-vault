// Copies text, also on a page the browser won't give a clipboard to. navigator.clipboard is there only on https and on
// this computer's own address, so a box opened at http://192.168.x.x:8080 has none; the older execCommand("copy") still
// works there from a tap.

/** -> true once the text is on the clipboard. `shown`: the element showing exactly this text; when nothing can copy it,
 *  it is left selected, for the user to copy by hand. `clip`, `doc`, `sel`: injectable for tests. */
export async function copyText(text, shown = null, { clip = globalThis.navigator?.clipboard, doc = globalThis.document, sel = globalThis.getSelection } = {}) {
  if (clip?.writeText) try { await clip.writeText(text); return true } catch {}
  let ok = false
  // Sets the copy itself, so what lands on the clipboard is `text`, however the page wraps or styles it.
  const set = e => { e.clipboardData?.setData("text/plain", text); if (e.clipboardData) { e.preventDefault(); ok = true } }
  if (shown) sel?.()?.selectAllChildren(shown) // some browsers copy nothing with nothing selected
  doc.addEventListener("copy", set, true)
  try { ok = doc.execCommand("copy") && ok } catch { ok = false } finally { doc.removeEventListener("copy", set, true) }
  if (ok) sel?.()?.removeAllRanges()
  return ok
}
