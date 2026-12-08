// A photo in a group chat (Apple Models/Groups/GroupPhoto.swift, #2996). A NIP-29 group isn't end-to-end encrypted, so
// the photo goes up as it is (prepared as a DM photo is: dm-photo.js preparePhoto, no metadata) to the account's
// Blossom servers (upload.js), and the kind 9 carries its link on its own line after the words, which every client
// shows, plus a NIP-92 imeta tag (url, m, x, dim, size) for the ones that read it.
import { imetaTag, mediaServers, uploadPhoto } from "./upload.js"
import { groupSendRefusal, sendGroupMessage } from "./groups.js"

/** The words, then the link on its own line; the link alone without words. */
export const groupPhotoContent = (text, url) => { const t = String(text ?? "").trim(); return t ? `${t}\n${url}` : url }

/** A drawable image's size, or null (the imeta leaves `dim` out then). */
export async function imageSize(file) {
  try { const b = await createImageBitmap(file); const out = { width: b.width, height: b.height }; b.close?.(); return out } catch { return null }
}

/**
 * Uploads `file` (already prepared) and sends it to `ref`'s group with `text`. -> null when it's on its way (its bubble
 * shows "Sending…" like any message), else why not. Throws the upload's own failure ("No media server took it. …").
 * `upload`, `servers`, `size` are for tests.
 */
export async function sendGroupPhoto(ctx, ref, text, file, { mentions = [], replyTo = null, upload = uploadPhoto, servers, size = imageSize, send = sendGroupMessage } = {}) {
  const no = groupSendRefusal(ref)
  if (no) return no
  const up = await upload(file, { ctx, servers: servers ?? await mediaServers(ctx) })
  const dim = await size(file)
  return send(groupPhotoContent(text, up.url), ref, { mentions, replyTo, imeta: [imetaTag({ ...up, ...(dim ?? {}) })] })
}

const PHOTO_LINK = /(?:^|\n)\s*https?:\/\/\S+\.(?:jpe?g|png|gif|webp|avif|heic)(?:\?\S*)?\s*$/i
/** A group row's preview of a message: its words without a trailing photo link, or "Photo" when that's all it is. */
export function groupPreviewText(text) {
  const t = String(text ?? "")
  if (!PHOTO_LINK.test(t)) return t
  const words = t.replace(PHOTO_LINK, "").trim()
  return words || "Photo"
}
