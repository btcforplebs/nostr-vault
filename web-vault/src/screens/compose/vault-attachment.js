// A file picked from the Vault in Compose (VaultMediaPicker.jsx) as a draft attachment. Pure, so the composer
// imports it without loading the picker, and node tests drive it.
import { aspectFromDim } from "../../net/media-mosaic.js"

/** What the picker offers: photos, GIFs and videos (a note's attachments), nothing else. */
export const pickable = b => b.kind === "photo" || b.kind === "gif" || b.kind === "video"

const EXT_MIME = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", avif: "image/avif", heic: "image/heic",
  gif: "image/gif", mp4: "video/mp4", mov: "video/quicktime", webm: "video/webm", m4v: "video/x-m4v" }
/** A type from the link's extension, for a server that listed none (the composer tells a video by its type). */
const guessMime = blob => EXT_MIME[(/\.([a-z0-9]+)(?:[?#]|$)/i.exec(blob?.url ?? "")?.[1] ?? "").toLowerCase()] ?? ""

/** A picked file as a draft attachment that is already up (draft-model.js photos): its link, hash, type, size and
 *  pixel size when the server said, so the note's imeta carries them as an upload's would. */
export function attachmentOf(blob, id) {
  const a = aspectFromDim(blob.dim), [w, h] = a ? blob.dim.toLowerCase().split("x").map(Number) : []
  return {
    id, status: "done", url: blob.url, preview: blob.url, sha256: blob.sha256, fromVault: true,
    ...((m => (m ? { mime: m } : {}))(blob.type || guessMime(blob))),
    ...(blob.size > 0 ? { size: blob.size } : {}), ...(w > 0 && h > 0 ? { width: w, height: h } : {}),
  }
}

/** Selection `sel` (hashes, in tap order) with `sha` toggled; never more than `room`. */
export const toggled = (sel, sha, room) => (sel.includes(sha) ? sel.filter(x => x !== sha) : sel.length < room ? [...sel, sha] : sel)

