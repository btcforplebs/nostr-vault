// "Photos and videos" on a group's page (Apple Views/Groups/GroupPageMediaSection.swift): the newest six, and See all.
// Nothing when the messages have none. A picture loads by itself only where the chat would load it (you, a follow, or
// one you revealed); anyone else's is a plain tile until it is opened. A video's tile never reads the video.
import { useState } from "preact/hooks"
import { imetaPreview, photoThumb, videoPoster } from "../../components/grid-thumb.js"
import { GridPhoto } from "../../components/MediaGrid.jsx"
import { MediaLightbox } from "../../components/MediaLightbox.jsx"
import { MEDIA_CELLS } from "../../net/group-page.js"
import { imageItem } from "../../net/note-media.js"
import { PageIcon, PageSection } from "./GroupPageParts.jsx"

/** One photo, or a video's still with a play mark, filling its square. `item`: { url, type, m }. */
export function PageTile({ item: { url, type, m }, open }) {
  const [broken, setBroken] = useState(false)
  const tags = m.tags, still = type === "video" ? videoPoster(url, tags) : ""
  return (
    <span class="gp-tile media-tile">
      {!open ? type !== "video" && <span class="gp-tile-wait"><PageIcon name="photo" size={24} width={1.8} /></span>
        : type === "video" ? still && !broken && <img src={still} alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer" onError={() => setBroken(true)} />
        : <GridPhoto item={imageItem(url, tags)} thumb={photoThumb(url, tags)} size={imetaPreview(url, tags).size} author={m.from} />}
      {type === "video" && <span class="gp-play"><PageIcon name="play" size={18} fill /></span>}
    </span>
  )
}

/** `media`: pageMedia's answer. */
export function GroupPageMedia({ media, opens }) {
  const [all, setAll] = useState(false)
  const [at, setAt] = useState(null)
  if (!media.length) return null
  return (
    <PageSection title="Photos and videos" more={media.length > MEDIA_CELLS && <button type="button" class="link" aria-expanded={all} onClick={() => setAll(!all)}>{all ? "Show fewer" : `See all ${media.length}`}</button>}>
      <div class="gp-media">
        {(all ? media : media.slice(0, MEDIA_CELLS)).map((x, i) => (
          <button key={x.url} type="button" aria-label={x.type === "video" ? "Open video" : "Open photo"} onClick={() => setAt(i)}><PageTile item={x} open={opens(x.m)} /></button>
        ))}
      </div>
      {at != null && <MediaLightbox items={lightboxItems(media, at, opens).items} start={lightboxItems(media, at, opens).start} author={media[at]?.m.from} onClose={() => setAt(null)} />}
    </PageSection>
  )
}

/** What the full-screen pager holds: the tapped one and those that may load by themselves, so opening one photo never
 *  asks a stranger's host for the next. -> { items, start }. Pure, for tests. */
export function lightboxItems(media, at, opens) {
  const kept = media.filter((x, i) => i === at || opens(x.m))
  return { items: kept.map(x => (x.type === "video" ? { url: x.url, type: "video" } : { ...imageItem(x.url, x.m.tags), type: "image" })), start: kept.indexOf(media[at]) }
}
