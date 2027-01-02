// Creating a NIP-29 group and the admin tools (Logen 2026-12-03 "I want to be able to do it all in vault"). Each action
// is signed as the signed-in account and waits for the relay's OK: null when the relay took it, else the relay's own
// reason (a non-creator on a pyramid relay sees "Only members of this relay can create a group"). The screens change
// once the relay's next 39000-39002 say so; a message delete also leaves the chat at once. Events: group-admin.js.
// Apple twin: Services/Groups/GroupService+Admin.swift (Tory); Android: service/groups/GroupService+Admin.kt (Ted).
import { groupAdminKit as K, groupRefOptions, ACCOUNT_CHANGED, NOT_SIGNED, READ_ONLY } from "./groups.js"
import { allowSignerAsk } from "./relay-auth.js"
import { AUTH_WAIT } from "./dm-read-auth.js"
import { GROUP_REF_ERRORS, groupKey, groupRef } from "./group-ref.js"
import {
  ADMIN_KINDS, createTags, deleteGroupTags, deleteMessageTags, detailsOf, editTags, inviteTags, newGroupId, newInviteCode, removeMemberTags,
} from "./group-admin.js"

export const DETAILS_NOT_LOADED = "The group's details haven't loaded yet."

/** group key -> the created_at of the last admin event this page sent there. */
const lastSent = new Map()
/** group key -> { at, details }: the last details this page's 9002 set, until the relay's 39000 catches up. */
const sentDetails = new Map()

/** Signs and publishes one admin event -> null when the relay took it, else why not. `strict`: `duplicate:` is a no.
 *  `onAsk`: only a tap on Create passes it: a bunker account's signer may be asked once for this relay's sign-in
 *  (relay-auth.js allowSignerAsk), and onAsk() runs when it is. */
async function act(ref, kind, tags, { strict = false, onAsk = null } = {}) {
  if (!K.canSign()) return READ_ONLY
  const gen = K.gen()
  // One admin event per group per second (pastSecond): the second of two in one second would be lost to the tie.
  await pastSecond(lastSent.get(groupKey(ref)) ?? 0)
  // The account may have switched during that wait: never sign as the new one (Tron #3017 MUST).
  if (gen !== K.gen()) return ACCOUNT_CHANGED
  const ev = await K.sign(kind, "", tags, gen)
  if (!ev) return gen === K.gen() ? NOT_SIGNED : ACCOUNT_CHANGED
  lastSent.set(groupKey(ref), ev.created_at)
  const forget = onAsk ? allowSignerAsk(ev.id, ref.relay, onAsk) : () => {}
  let r
  try { r = await K.publish(ref, ev, { strict, extra: onAsk ? AUTH_WAIT.nip46 : 0 }) } finally { forget() }
  if (gen !== K.gen()) return ACCOUNT_CHANGED
  return r.state === "sent" ? null : r.reason
}

/** Waits until the clock is past `at` (seconds). The relay stamps the group's 39000 with the time of the event that
 *  changed it, so a 9002 in the same second as its 9007 makes a 39000 that ties the first one, and the relay keeps the
 *  first (no name, measured on pyramid v1.5.0). */
async function pastSecond(at, sleep = ms => new Promise(r => setTimeout(r, ms))) {
  while (Math.floor(Date.now() / 1000) <= at) await sleep(1000 - (Date.now() % 1000) + 5)
}

/**
 * Makes a group on `relay`: a 9007, then a full 9002 with `details` ({ name, about, picture, closed }). The group joins
 * the account's rows only once the relay took the 9007. -> { state: "created", ref } | { state: "createdWithoutDetails",
 * ref, reason } (the relay made it but refused its details: it's on the rows, named by its id until an admin edits it)
 * | { state: "failed", reason }. `onAsk()`: the signer is being asked to sign in to `relay` (a bunker account; once per
 * call). `id` is for tests.
 */
export async function createGroup(relay, details, { id = newGroupId(), onAsk = () => {} } = {}) {
  if (!K.canSign()) return { state: "failed", reason: READ_ONLY }
  const checked = groupRef(relay, id, groupRefOptions())
  if (!checked.ref) return { state: "failed", reason: GROUP_REF_ERRORS[checked.error] ?? GROUP_REF_ERRORS.badRelay }
  const ref = checked.ref, gen = K.gen()
  const release = K.hold(ref.relay)
  try {
    // A `duplicate:` is the id being taken (or a deleted group's), never our group: not created.
    const made = await act(ref, ADMIN_KINDS.createGroup, createTags(ref), { strict: true, onAsk })
    if (made) return { state: "failed", reason: made }
    if (gen !== K.gen()) return { state: "failed", reason: ACCOUNT_CHANGED }
    // Closed or private as asked: into the 10009's encrypted part at once, not the public tags until its 39000 lands.
    K.added(ref, String(details.name ?? "").trim(), !!(details.closed || details.private))
    const edited = await act(ref, ADMIN_KINDS.editMetadata, editTags(ref, details, null))
    if (gen !== K.gen()) return { state: "failed", reason: ACCOUNT_CHANGED }
    // Asked again now that the relay has the group and lists us.
    K.reopen(ref)
    return edited ? { state: "createdWithoutDetails", ref, reason: edited } : { state: "created", ref }
  } finally { release() }
}

/** Name, about, photo and open/closed in one full 9002 on top of the group's current relay-signed 39000. */
export async function editGroup(ref, details) {
  const tags = editTags(ref, details, K.state(ref)?.metadataTags)
  if (!K.state(ref)?.metadataTags || !tags) return DETAILS_NOT_LOADED
  const why = await act(ref, ADMIN_KINDS.editMetadata, tags)
  if (!why) { sentDetails.set(groupKey(ref), { at: lastSent.get(groupKey(ref)), details: { ...details } }); K.reopen(ref) }
  return why
}

/** The group's details as the next edit should start them: the relay's 39000, or what this page set last if the relay's
 *  newer 39000 hasn't arrived yet (a slow relay: the toggle right after an edit must not send the old name back). */
export function currentDetails(ref) {
  const st = K.state(ref), sent = sentDetails.get(groupKey(ref))
  return sent && sent.at > (st?.metadataAt ?? 0) ? { ...sent.details } : detailsOf(st?.info, ref)
}

/** Invite only on or off: the same full 9002 with only `closed` changed. */
export function setInviteOnly(ref, on) {
  return editGroup(ref, { ...currentDetails(ref), closed: !!on })
}

export const removeMember = (ref, pk) => act(ref, ADMIN_KINDS.removeUser, removeMemberTags(ref, pk))

/** Deletes a message for everyone (9005); it leaves the chat once the relay takes it. */
export async function deleteGroupMessage(ref, id) {
  const why = await act(ref, ADMIN_KINDS.deleteEvent, deleteMessageTags(ref, id))
  if (!why) K.dropMessages(ref, [String(id).toLowerCase()])
  return why
}

/** Makes an invite code (9009). -> { code } or { reason }. */
export async function makeInvite(ref) {
  const code = newInviteCode()
  const why = await act(ref, ADMIN_KINDS.createInvite, inviteTags(ref, code))
  return why ? { reason: why } : { code }
}

/** Deletes the group on its relay (9008); once taken, it leaves the rows and the 10009. */
export async function deleteGroup(ref) {
  const why = await act(ref, ADMIN_KINDS.deleteGroup, deleteGroupTags(ref))
  if (!why) K.forget(ref)
  return why
}
