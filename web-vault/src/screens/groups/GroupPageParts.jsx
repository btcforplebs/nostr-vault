// What the sections of a group's page share (Apple Views/Groups/GroupPageParts.swift): the heading, the card's rows, a
// person's face, and the sheet its longer lists open in.
import { useEffect } from "preact/hooks"
import { Avatar } from "../../components/Avatar.jsx"
import { backCloses } from "../../components/back-closes.js"
import { Dialog } from "../../components/Moderation.jsx"
import { MessageName } from "../../components/MessageName.jsx"
import { voiceFaceShown } from "../../net/voice-minimise.js"

const PATHS = {
  lock: "M7 11V8a5 5 0 0 1 10 0v3M6 11h12a1 1 0 0 1 1 1v7a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-7a1 1 0 0 1 1-1z",
  open: "M7 11V8a5 5 0 0 1 9.6-2M6 11h12a1 1 0 0 1 1 1v7a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-7a1 1 0 0 1 1-1z",
  hidden: "M3 3l18 18M10.6 5.1A10.4 10.4 0 0 1 12 5c5.5 0 9 5 10 7a16 16 0 0 1-3.2 4M6.5 6.6A16 16 0 0 0 2 12c1 2 4.5 7 10 7a10 10 0 0 0 5-1.4M9.9 9.9a3 3 0 0 0 4.2 4.2",
  people: "M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM2 21v-1a7 7 0 0 1 14 0v1M16.5 3.4a4 4 0 0 1 0 7.2M22 21v-1a7 7 0 0 0-4-6.3",
  chat: "M21 11.5a8.4 8.4 0 0 1-9 8.4 8.6 8.6 0 0 1-3.8-.9L3 21l1.9-5.2A8.4 8.4 0 0 1 12 3.5a8.4 8.4 0 0 1 9 8z",
  share: "M12 15V3M7.5 7.5 12 3l4.5 4.5M5 11v8a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-8",
  back: "M15 5l-7 7 7 7",
  chevron: "M9 5l7 7-7 7",
  clock: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 7v5l3 2",
  link: "M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1",
  relay: "M4 4h16v6H4zM4 14h16v6H4zM8 7h.01M8 17h.01",
  key: "M15 9a4 4 0 1 0-3.9 4L9 15H7v2H5v3H3v-3l6.3-6.3M15.5 8.5h.01",
  more: "M5 12h.01M12 12h.01M19 12h.01",
  photo: "M4 5h16v14H4zM4 16l5-5 4 4 3-3 4 4M15 9h.01",
  play: "M8 5v14l11-7z",
}
export const PageIcon = ({ name, size = 18, width = 2, fill = false }) => (
  <svg class="gp-icon" viewBox="0 0 24 24" width={size} height={size} fill={fill ? "currentColor" : "none"} stroke="currentColor" stroke-width={width}
    stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={PATHS[name]} /></svg>
)

/** A heading, an optional button at its right, and what is under it. */
export function PageSection({ title, more, children }) {
  return (
    <section class="gp-section" aria-label={title}>
      <div class="gp-section-head"><h4>{title}</h4>{more}</div>
      {children}
    </section>
  )
}

/** The square mark at the front of a link's or the relay's row. */
export const PageMark = ({ name }) => <span class="gp-mark" aria-hidden="true"><PageIcon name={name} size={17} /></span>

/** A person's picture. Someone outside your web gets their constellation: their picture is never fetched, since its
 *  host would learn you looked (the voice room's rule, voiceFaceShown; `trust` its inputs). */
export const PageFace = ({ pubkey, size = 34, trust }) => <Avatar pubkey={pubkey} size={size} load={voiceFaceShown(pubkey, trust)} stars liveTap={false} />

/** One person: face, name, and why they are listed. */
export const PagePerson = ({ pubkey, note, trust, children }) => (
  <li class="gp-row gp-person">
    <a href={`#/profile/${pubkey}`}><PageFace pubkey={pubkey} trust={trust} /><span class="gp-person-name"><MessageName pubkey={pubkey} /></span>
      {note && <span class="gp-person-note">{note}</span>}</a>
    {children}
  </li>
)

/** A longer list or the settings, over the page: Done, Esc, Back or a click outside closes it. */
export function PageSheet({ title, onClose, children }) {
  useEffect(() => backCloses(onClose), [])
  return (
    <Dialog label={title} onClose={onClose}>
      <div class="gp-sheet">
        <div class="gp-sheet-head"><h3>{title}</h3><button type="button" class="small" onClick={onClose}>Done</button></div>
        {children}
      </div>
    </Dialog>
  )
}
