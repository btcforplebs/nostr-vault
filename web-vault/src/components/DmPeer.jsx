// A conversation's face and name (net/dm-room.js): one person's, or a room's (Apple #2945: two overlapping pictures
// and the names). A stranger's picture still waits until you follow them: drawn, it would tell their server your IP.
import { Fragment } from "preact"
import { Avatar } from "./Avatar.jsx"
import { MessageName } from "./MessageName.jsx"
import { isRoom, membersOf } from "../net/dm-room.js"

/** Whether to load a picture for `pk`: only for someone you follow. */
const loads = (follows, pk) => (follows ?? []).includes(pk)

export function PeerFace({ id, size, follows }) {
  if (!isRoom(id)) return <Avatar pubkey={id} size={size} load={loads(follows, id)} />
  const [a, b] = membersOf(id)
  const small = Math.round(size * 0.7)
  return (
    <span class="dm-room-face" style={{ width: `${size}px`, height: `${size}px` }} aria-hidden="true">
      <span class="dm-room-back"><Avatar pubkey={a} size={small} load={loads(follows, a)} /></span>
      <span class="dm-room-front"><Avatar pubkey={b} size={small} load={loads(follows, b)} /></span>
    </span>
  )
}

/** "Alice, Bob and Carol" for a room; the person's name for a one-to-one. */
export function PeerName({ id }) {
  if (!isRoom(id)) return <MessageName pubkey={id} />
  const pks = membersOf(id)
  return <span class="dm-room-name">{pks.map((pk, i) => <Fragment key={pk}>{i ? (i === pks.length - 1 ? " and " : ", ") : ""}<MessageName pubkey={pk} /></Fragment>)}</span>
}

/** Who a failed room message missed, under its bubble: "Not sent to Bob, Carol". */
export const MissedNames = ({ missed }) => (missed?.length ? <> to {missed.map((pk, i) => <Fragment key={pk}>{i ? ", " : ""}<MessageName pubkey={pk} /></Fragment>)}</> : null)
