// What the extra-relay checks remember (dm-extra-relays.js), per account, so a sign-out takes it (haven/vault.js
// accountKeys: every key ending ":<pubkey>"). How far each relay was read, which ones are left out for now, and which
// accounts have no Never Connect list.
import { loadAccounts, loadSession } from "../session.js"

const READS = "nv-extra-relays", INBOX = "nv-inbox-read-to", NO_LIST = "nv-extra-no-never"
export const SKIP_SIGN_IN = 7 * 86400, SKIP_DEAD = 86400 // seconds
const NO_LIST_FOR = 86400

const object = v => (v && typeof v === "object" && !Array.isArray(v) ? v : {})
const time = v => (Number.isSafeInteger(v) && v > 0 ? v : 0)

/**
 * One account's marks, one per relay and kind of message. A mark is { through, at, top, until } in seconds: read to the end up to `through`, last at `at`;
 * `until` set: a read that was cut short, which began at `top` and has got down to there.
 * Nothing is written once the account isn't the one signed in: that would leave its relays behind after a sign-out.
 */
export function extraState(me, storage = globalThis.localStorage) {
  let all = {}
  try { all = object(JSON.parse(storage.getItem(`${READS}:${me}`))) } catch {}
  const reads = object(all.reads), skips = object(all.skips)
  const save = () => {
    try { if (loadSession(storage)?.pubkey === me) storage.setItem(`${READS}:${me}`, JSON.stringify({ reads, skips })) } catch {}
  }
  return {
    read(url, kind) { const r = object(object(reads[url])[kind]); return { through: time(r.through), at: time(r.at), top: time(r.top), until: time(r.until) } },
    setRead(url, kind, mark) { reads[url] = { ...object(reads[url]), [kind]: mark }; save() },
    /** Left out until then. A time further off than any skip lasts means the clock was ahead: not left out. */
    skipped(url, now) { const t = time(skips[url]); return t > now && t <= now + SKIP_SIGN_IN },
    skip(url, until) { skips[url] = until; save() },
  }
}

/**
 * How new the newest wrap here was before the extra relays added theirs, in seconds; null: nothing noted. Messages reads
 * its inbox back to the newest message this browser holds (dms.js load), and one that came from an extra relay says
 * nothing about how far the inbox was read. Noted once, until the inbox was read whole again.
 */
export function inboxReadTo(me, storage = globalThis.localStorage) {
  try { return time(Number(storage.getItem(`${INBOX}:${me}`))) || null } catch { return null }
}
export function noteInboxReadTo(me, at, storage = globalThis.localStorage) {
  try { if (at && !inboxReadTo(me, storage) && loadSession(storage)?.pubkey === me) storage.setItem(`${INBOX}:${me}`, String(at)) } catch {}
}
export function inboxReadWhole(me, storage = globalThis.localStorage) {
  try { storage.removeItem(`${INBOX}:${me}`) } catch {}
}

/** "This account has no Never Connect list": believed for a day. */
export function hasNoList(pubkey, now, storage = globalThis.localStorage) {
  try { const age = now - time(Number(storage.getItem(`${NO_LIST}:${pubkey}`))); return age >= 0 && age < NO_LIST_FOR } catch { return false }
}
export function setNoList(pubkey, now, storage = globalThis.localStorage) {
  try { if (loadAccounts(storage).some(a => a.pubkey === pubkey)) storage.setItem(`${NO_LIST}:${pubkey}`, String(now)) } catch {}
}
