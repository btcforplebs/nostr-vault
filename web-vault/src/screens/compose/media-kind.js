/** What the picker, a drop or a paste may attach: photos, videos and audio (ComposeView+Attachments), nothing else. */
export const isMedia = f => /^(image|video|audio)\//.test(f?.type ?? "")
const mimeOf = m => m?.mime ?? m?.type ?? m?.file?.type ?? ""
export const isVideo = m => /^video\//.test(mimeOf(m))
export const isAudio = m => /^audio\//.test(mimeOf(m))
