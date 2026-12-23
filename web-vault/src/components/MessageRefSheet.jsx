// What a card in a message opens for a kind with no screen of its own: a listing as the Marketplace draws it, anything
// else its title and words. Opened by a tap only. No pictures but the listing's own.
import { createPortal } from "preact/compat"
import { MessageName } from "./MessageName.jsx"
import { Dialog } from "./Moderation.jsx"
import { NoteText } from "./NoteText.jsx"
import { ListingView } from "../readers/MarketplaceScreen.jsx"
import { parseListing } from "../readers/market.js"
import { actionContext } from "../net/actions.js"
import { kindLabel } from "../net/message-refs.js"
import { refText } from "./MessageCard.jsx"

/** On the page, not in the bubble: holding or swiping in it must not reach the message under it. */
export const MessageRefSheet = props => createPortal(<RefSheet {...props} />, document.body)

function RefSheet({ event, onClose }) {
  const listing = parseListing(event)
  if (listing) return <Dialog label="Listing" onClose={onClose}><ListingView ctx={actionContext()} listing={listing} onBack={onClose} /></Dialog>
  const label = kindLabel(event.kind)
  const summary = event.tags?.find(t => t[0] === "summary" || t[0] === "description")?.[1]
  return (
    <Dialog label={label} onClose={onClose}>
      <p class="muted small">{label} · <a href={`#/profile/${event.pubkey}`} onClick={onClose}><MessageName pubkey={event.pubkey} /></a></p>
      <h3>{refText(event)}</h3>
      <NoteText content={summary || event.content} depth={1} dm images={false} />
      <button type="button" onClick={onClose}>Close</button>
    </Dialog>
  )
}
