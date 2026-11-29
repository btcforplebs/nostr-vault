// Settings › Appearance › Posts: Carded (the default, every post its own card) or Uncarded (posts stacked flat, edge to
// edge, a thin glowing accent line where the gap between cards was). Logen 2026-11-29. Kept in this browser under the
// iPhone's and Android's key and values (`postStyle` = "carded" | "uncarded"). The page carries Uncarded as
// <html data-post-style="uncarded">, which styles/post-style.css keys on; public/theme-boot.js sets it before paint.

export const POST_STYLE_KEY = "postStyle"
export const POST_STYLES = ["carded", "uncarded"]
export const POST_STYLE_DEFAULT = "carded"
export const POST_STYLE_LABELS = { carded: "Carded", uncarded: "Uncarded" }

/** The saved choice; anything that isn't one of the choices is Carded. */
export function postStyle(storage = globalThis.localStorage) {
  try {
    const v = storage?.getItem?.(POST_STYLE_KEY)
    return POST_STYLES.includes(v) ? v : POST_STYLE_DEFAULT
  } catch { return POST_STYLE_DEFAULT }
}

/** Puts a choice on the page: data-post-style="uncarded" on <html>, nothing for Carded. */
export function paintPostStyle(style, doc = globalThis.document) {
  if (!doc?.documentElement) return
  if (style === "uncarded") doc.documentElement.dataset.postStyle = "uncarded"
  else delete doc.documentElement.dataset.postStyle
}

export function setPostStyle(style, storage = globalThis.localStorage, doc = globalThis.document) {
  const v = POST_STYLES.includes(style) ? style : POST_STYLE_DEFAULT
  try { storage?.setItem?.(POST_STYLE_KEY, v) } catch {}
  paintPostStyle(v, doc)
}

/** At startup: paints the saved choice, and follows another tab changing it. */
export function startPostStyle(win = globalThis) {
  paintPostStyle(postStyle(win?.localStorage), win?.document)
  win?.addEventListener?.("storage", e => { if (e.key === POST_STYLE_KEY) paintPostStyle(postStyle(win?.localStorage), win?.document) })
}
