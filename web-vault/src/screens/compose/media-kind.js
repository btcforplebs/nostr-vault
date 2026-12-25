/** What the picker, a drop or a paste may attach: photos, videos and audio (ComposeView+Attachments), nothing else. */
export const isMedia = f => /^(image|video|audio)\//.test(f?.type ?? "")
const mimeOf = m => m?.mime ?? m?.type ?? m?.file?.type ?? ""
export const isVideo = m => /^video\//.test(mimeOf(m))
export const isAudio = m => /^audio\//.test(mimeOf(m))

const EXT = { heic: "image/heic", heif: "image/heif", jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", avif: "image/avif",
  mp4: "video/mp4", m4v: "video/x-m4v", mov: "video/quicktime", webm: "video/webm", mp3: "audio/mpeg", m4a: "audio/mp4", ogg: "audio/ogg", opus: "audio/opus", wav: "audio/wav", flac: "audio/flac" }
/** `file`, with the type its name says when the browser gave none (a HEIC on some desktops), else as it is. */
export function withType(file) {
  const type = !file?.type && EXT[/\.([a-z0-9]+)$/i.exec(file?.name ?? "")?.[1]?.toLowerCase()]
  return type ? new File([file], file.name, { type, lastModified: file.lastModified }) : file
}
