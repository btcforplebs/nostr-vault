// "Recent activity" on a group's page (Apple Views/Groups/GroupPageActivitySection.swift): the newest messages, and one
// Reveal row for newer ones from outside your web. A tap opens the chat; in a group you haven't joined the rows are
// only to read.
import { MessageName } from "../../components/MessageName.jsx"
import { ago } from "../../components/time.js"
import { lastPreview } from "../../net/dms.js"
import { ACTIVITY_ROWS, heldLabel, messageParts } from "../../net/group-page.js"
import { groupPreviewText } from "../../net/message-line.js"
import { PageFace, PageIcon, PageSection } from "./GroupPageParts.jsx"
import { PageTile } from "./GroupPageMedia.jsx"

function Row({ m, me, trust, opens }) {
  const photo = opens(m) ? messageParts(m).media.find(x => x.type === "image") : null
  return <>
    <PageFace pubkey={m.from || me} trust={trust} />
    <span class="gp-row-text">
      <span class="gp-row-head"><span class="gp-row-name">{m.mine ? "You" : <MessageName pubkey={m.from} />}</span><time datetime={new Date(m.at * 1000).toISOString()}>{ago(m.at)}</time></span>
      <span class="gp-row-line">{lastPreview(groupPreviewText(m.text))}</span>
    </span>
    {photo && <span class="gp-row-photo"><PageTile item={{ ...photo, m }} open /></span>}
  </>
}

/** `activity`: pageActivity's answer. `opens(m)`: whether a sender's pictures may load by themselves. */
export function GroupPageActivity({ st, activity: { rows, held }, me, trust, opens, inGroup, onOpenChat, onReveal }) {
  return (
    <PageSection title="Recent activity" more={inGroup && <button type="button" class="link" onClick={onOpenChat}>Open chat</button>}>
      <div class="gp-card">
        {rows.map(m => inGroup
          ? <button key={m.id} type="button" class="gp-row gp-activity" onClick={onOpenChat}><Row m={m} me={me} trust={trust} opens={opens} /></button>
          : <div key={m.id} class="gp-row gp-activity"><Row m={m} me={me} trust={trust} opens={opens} /></div>)}
        {held.length > 0 && (
          <button type="button" class={`gp-held${rows.length ? " after" : ""}`} onClick={() => onReveal(held.slice(0, ACTIVITY_ROWS))} aria-label={`${heldLabel(held)}. Reveal`}>
            <PageIcon name="hidden" size={17} /><span>{heldLabel(held)}</span><strong>Reveal</strong>
          </button>
        )}
        {!rows.length && !held.length && <p class="gp-empty" role="status">{st?.peekProblem ? "Join to see the chat." : st?.problem ? "The chat didn't load." : st?.loaded ? "No messages yet" : "Loading…"}</p>}
      </div>
    </PageSection>
  )
}
