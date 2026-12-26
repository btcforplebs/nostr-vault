// "Links" on a group's page (Apple Views/Groups/GroupPageLinksSection.swift): the newest web links from the chat, with
// their page's title when link previews are on and the site lets a browser read it. Nothing when there are none.
import { useEffect, useState } from "preact/hooks"
import { cachedPreview, loadPreview } from "../../components/link-preview.js"
import { mayFetchPreview, previewShown } from "../../components/LinkCard.jsx"
import { MessageName } from "../../components/MessageName.jsx"
import { ago } from "../../components/time.js"
import { clean } from "../../net/clean-mode.js"
import { shortLink } from "../../net/group-page.js"
import { PageMark, PageSection } from "./GroupPageParts.jsx"

function LinkRow({ url, m, load }) {
  const [meta, setMeta] = useState(() => cachedPreview(url))
  useEffect(() => {
    setMeta(cachedPreview(url))
    if (!mayFetchPreview(url, load)) return
    let live = true
    loadPreview(url).then(p => { if (live) setMeta(p) })
    return () => { live = false }
  }, [url, load])
  const short = shortLink(url)
  return (
    <a class="gp-row gp-link" href={url} target="_blank" rel="noopener noreferrer" title={url}>
      <PageMark name="link" />
      <span class="gp-row-text">
        <span class="gp-link-title">{clean(previewShown(meta, load)?.title) || short.split("/")[0]}</span>
        <span class="gp-link-sub">{short}</span>
        <span class="gp-link-sub">{m.mine ? "You" : <MessageName pubkey={m.from} />} · {ago(m.at)}</span>
      </span>
    </a>
  )
}

/** `links`: pageLinks' answer. `opens(m)`: whether that sender's links may be read for a title. */
export const GroupPageLinks = ({ links, opens }) => links.length ? (
  <PageSection title="Links"><div class="gp-card">{links.map(x => <LinkRow key={x.url} {...x} load={opens(x.m)} />)}</div></PageSection>
) : null
