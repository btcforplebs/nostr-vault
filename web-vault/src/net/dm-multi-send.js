// Several photos, videos and Vault items in one DM send (the + menu, components/GroupAttach.jsx; Android DMMultiSend,
// #3354, and Apple DMMediaSender). NIP-17 has no message holding several files, so each goes as its own message, in the
// tray's order, after the words:
//   - the words (if any) as a kind 14;
//   - a picked photo or video locked as a kind 15 (dm-file.js), as one photo always went;
//   - a Vault item (already on your public media servers) as its link in a kind 14 of its own, as on Android.
// Each waits for the next second so they sort in order (created_at is in seconds). The reply (an e tag) rides the first.
// One that fails stays in the thread as "Not sent" with Try again (dms.js); the rest still go. Cancel on the signer's
// pill stops them all: the rest are kept as "Not sent" without being uploaded or signed.
import { cancelMark, cancelledSince } from "../signer/signer-retry.js"

/** The messages one send makes, in order. `items`: the tray's ({ file?, hosted?, video }).
 *  -> [{ kind: "text", text } | { kind: "file", item } | { kind: "link", url }] */
export function dmSendPlan(text, items = []) {
  const steps = []
  if (text) steps.push({ kind: "text", text })
  for (const item of items) {
    if (item.hosted?.url) steps.push({ kind: "link", url: item.hosted.url })
    else if (item.file) steps.push({ kind: "file", item })
  }
  return steps
}

const sleep = ms => new Promise(ok => setTimeout(ok, ms))

/** Sends `steps` one after another. `send(text, opts)` is dms.js sendMessage for this conversation; `lockFile(item)` is
 *  the `prepare` that uploads a picked item locked. The first message carries `replyTo`. Resolves to the error messages
 *  of the sends that failed (each also stays in the thread as "Not sent"). `clock`/`wait` are for the tests. */
export async function sendDmBatch(steps, { send, lockFile, replyTo = null, clock = () => Date.now(), wait = sleep } = {}) {
  const failed = [], mark = cancelMark()
  let halted = false
  let last = -1 // the second the previous message was stamped in, or a later one
  for (const [n, step] of steps.entries()) {
    // A timer can wake a little before the second it was set for (by the wall clock, which created_at reads), so the
    // clock is read again and the wait goes on until a new second has really begun: never two in one second.
    if (last >= 0) for (let ms; (ms = (last + 1) * 1000 - clock()) > 0;) await wait(ms)
    last = Math.floor(clock() / 1000)
    halted ||= cancelledSince(mark)
    const re = { ...(n === 0 ? { replyTo } : {}), ...(halted ? { halted } : {}) }
    try {
      if (step.kind === "file") {
        const word = step.item.video ? "video" : "photo"
        await send("", { ...re, preview: `(${word})`, prepare: () => lockFile(step.item) })
      } else await send(step.kind === "link" ? step.url : step.text, re)
    } catch (err) { failed.push(err); halted ||= !!err?.cancelled }
    // A file is stamped once its upload is done (dms.js), so the next message waits for a second after that.
    if (step.kind === "file") last = Math.max(last, Math.floor(clock() / 1000))
  }
  return failed
}
