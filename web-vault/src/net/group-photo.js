// Photos and videos in a group chat (Apple Models/Groups/GroupPhoto.swift #2996, Views/Groups/GroupMediaSender.swift
// #3171). A NIP-29 group isn't end-to-end encrypted, so each item goes up as it is (a photo prepared as a DM photo is:
// dm-photo.js preparePhoto, no metadata) to the account's Blossom servers (upload.js); an item picked from the Vault is
// already up and goes as its link. Then ONE kind 9: the words, each link on its own line, which every client shows,
// plus a NIP-92 imeta tag per item (url, m, x, dim, size) for the ones that read it. If any upload fails, nothing is sent.
import { imetaTag, mediaServers, serverUrl, uploadPhoto } from "./upload.js"
import { groupSendRefusal, sendGroupMessage } from "./groups.js"
import { mediaType } from "./media.js"

/** At most this many photos and videos in one message (Apple ChatAttachMenu: up to 10). */
export const MAX_GROUP_MEDIA = 10

/** The words, then each link on its own line; the links alone without words. */
export const groupMediaContent = (text, urls) => [String(text ?? "").trim(), ...(urls ?? [])].filter(Boolean).join("\n")
/** One photo: the words, then its link on its own line. */
export const groupPhotoContent = (text, url) => groupMediaContent(text, [url])

const EXT = { "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp", "image/avif": "avif", "image/heic": "heic",
  "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm", "video/x-m4v": "m4v" }
/** The link as sent: with the file's extension when its last part has none (Apple GroupPhoto.link), so a client that
 *  only reads the text still knows a photo from a video. */
export function linkWithExtension(url, mime) {
  const ext = EXT[String(mime ?? "").toLowerCase()]
  if (!ext) return url
  try {
    const u = new URL(url)
    if (/\.[a-z0-9]{2,5}$/i.test(u.pathname.split("/").pop() ?? "")) return url
    u.pathname += `.${ext}`
    return u.toString()
  } catch { return url }
}

/** A drawable image's size, or null (the imeta leaves `dim` out then). */
export async function imageSize(file) {
  try { const b = await createImageBitmap(file); const out = { width: b.width, height: b.height }; b.close?.(); return out } catch { return null }
}

/** "Uploading 2 of 3…" while several go up (Apple DMMultiAttach.progress); "Uploading…" for one. */
export const uploadStage = (index, count) => (count > 1 ? `Uploading ${index + 1} of ${count}…` : "Uploading…")

/**
 * Sends `items` to `ref`'s group in one kind 9 with `text`. An item is { file } (prepared already; uploaded here) or
 * { hosted: { url, sha256, mime?, size?, width?, height? } } (from the Vault: sent by its link, not uploaded again).
 * Every upload runs first; if any fails it throws ("Photo 2 of 3: …") and nothing is sent, so the draft can go again.
 * -> null when the message is on its way (its bubble shows "Sending…"), else why not.
 * `onStage(text | "")` follows the uploads. `upload`, `servers`, `size`, `send`, `refuse` are for tests.
 */
export async function sendGroupMedia(ctx, ref, text, items, { mentions = [], replyTo = null, onStage = () => {}, upload = uploadPhoto, servers, size = imageSize, send = sendGroupMessage, refuse = groupSendRefusal } = {}) {
  const no = refuse(ref)
  if (no) return no
  const list = (items ?? []).slice(0, MAX_GROUP_MEDIA)
  if (!list.length) return send(text, ref, { mentions, replyTo })
  let where = null
  const links = [], imeta = [], failed = []
  for (const [i, item] of list.entries()) {
    onStage(uploadStage(i, list.length))
    try {
      if (item.hosted) {
        const h = item.hosted
        // A box's LAN link (Vault › Media in box mode) would reach nobody else in the group.
        if (!serverUrl(h.url)) throw new Error("its link only works on this network")
        const url = linkWithExtension(h.url, h.mime)
        links.push(url); imeta.push(imetaTag({ ...h, url }))
        continue
      }
      where ??= servers ?? await mediaServers(ctx)
      const up = await upload(item.file, { ctx, servers: where })
      const dim = /^image\//.test(item.file?.type ?? "") ? await size(item.file) : null
      const url = linkWithExtension(up.url, up.mime)
      links.push(url); imeta.push(imetaTag({ ...up, url, ...(dim ?? {}) }))
    } catch (err) {
      failed.push(`${list.length > 1 ? `${itemName(item)} ${i + 1} of ${list.length}` : itemName(item)}: ${err?.message || err}`)
    }
  }
  onStage("")
  if (failed.length) throw new Error(`Nothing was sent. ${failed.join(" · ")}`)
  return send(groupMediaContent(text, links), ref, { mentions, replyTo, imeta })
}

const itemName = item => (/^video\//.test(item.file?.type ?? item.hosted?.mime ?? "") ? "Video" : "Photo")

/** One photo (the single-photo path before #3171; kept for its callers and tests). */
export const sendGroupPhoto = (ctx, ref, text, file, opts = {}) => sendGroupMedia(ctx, ref, text, [{ file }], opts)

const MEDIA_LINE = /^\s*https?:\/\/\S+\.(?:jpe?g|png|gif|webp|avif|heic|mp4|mov|webm|m4v)(?:\?\S*)?\s*$/i
/** A message's media links at its end, one per line (as sendGroupMedia writes them), and the words before them. */
export function splitTrailingMedia(text) {
  const lines = String(text ?? "").split("\n")
  const media = []
  while (lines.length && MEDIA_LINE.test(lines.at(-1))) media.unshift(lines.pop().trim())
  return { words: lines.join("\n").trim(), media }
}

/** A group row's preview of a message: its words without the trailing photo and video links, or what they are
 *  ("Photo", "Video", "3 photos", "2 photos, 1 video") when that's all it is. */
export function groupPreviewText(text) {
  const t = String(text ?? "")
  const { words, media } = splitTrailingMedia(t)
  if (!media.length) return t
  if (words) return words
  const videos = media.filter(u => mediaType(u) === "video").length, photos = media.length - videos
  const part = (n, one) => (n === 1 ? `1 ${one}` : `${n} ${one}s`)
  if (!videos) return photos === 1 ? "Photo" : part(photos, "photo")
  if (!photos) return videos === 1 ? "Video" : part(videos, "video")
  return `${part(photos, "photo")}, ${part(videos, "video")}`
}

/** The message box once a message with media went: empty when it still holds what was sent (`sent`, trimmed), else
 *  what was typed while the upload ran, kept. */
export const boxAfterSend = (current, sent) => (String(current ?? "").trim() === sent ? "" : String(current ?? ""))
