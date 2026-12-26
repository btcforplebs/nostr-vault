// The way to the Linux app around this page, which holds the key and signs (signer/app.js uses it). APP_SIGNER.md, next
// to this file, has every message and answer: change both together. The key and its password never cross here; every
// question and password box is the app's own window, never the page.
import { BOX } from "../box/mode.js"
import { LINUX_CLIENT_NAME, clientName } from "../net/client-tag.js"

export const VERSION = 1
export const ASK_EVENT = "nv-signer-ask"
export const ANSWER_EVENT = "nv-signer-answer"

/** How long the app gets to say it is there. */
const HELLO_MS = 3_000
/** How long a request gets: longer than the app's own question, which stands for five minutes. */
const ANSWER_MS = 6 * 60_000
/** A step the person works through in the app's window: typing, saving a key, reading. */
const SCREEN_MS = 60 * 60_000

/** Only the Linux app's window, on the page a box serves: everywhere else nothing is asked and nothing new shows. */
const inTheApp = () => BOX && clientName() === LINUX_CLIENT_NAME

const real = { here: inTheApp, target: () => globalThis, helloMs: HELLO_MS, answerMs: ANSWER_MS, screenMs: SCREEN_MS }
let channel = real
let answered = false // the app has answered a hello since this page opened
/** Tests put a stand-in at the other end: { here: () => true, target: () => EventTarget, … }. None puts it back. */
export const setAppChannel = given => { answered = false; channel = given ? { ...real, ...given } : real }

/** Our own sentences (`fixed`: a screen may show them as they are). `code`s are the app's, or "no_answer" / "closed". */
const WORDS = {
  secret_key: "This has a secret key in it, so it wasn't signed. Take the key out, then try again.",
  mesh: "Your key on this computer doesn't sign that for a mesh address, so nothing was sent.",
  no_server: "This didn't say which media server it's for, so it wasn't signed.",
  unclear_login: "The address to log in to isn't clear, so it wasn't signed.",
  wrong_date: "This computer's clock looks wrong, so it wasn't signed. Check the date and time, then try again.",
  bad_request: "The app couldn't read what it was asked to sign, so nothing was signed.",
  not_saved: "The app couldn't save its record of this, so nothing was signed. Is this computer's disk full?",
  declined: "You said no, so nothing was signed.",
  cancelled: "You cancelled, so nothing changed.",
  no_key: "This account's key isn't on this computer any more. Add it again under Accounts › Add Account.",
  locked: "Your key is locked, so nothing was signed. Try again, and type its password in the window that opens.",
  signer_gone: "The part of the app that keeps your key stopped, so nothing was signed. Quit Nostr Vault and open it again.",
  wrong_place: "The app only signs for the vault on this computer, so nothing was signed.",
  no_answer: "The app didn't answer, so nothing was signed. Quit Nostr Vault and open it again.",
  closed: "You signed out or switched accounts, so nothing was signed.",
}
const OTHER = "The app couldn't do that, so nothing changed. Try again."
/** Nobody said no: whoever asks many times in a row stops, and may ask again later (nip46.js `unreachable`). */
const NO_ANSWER = new Set(["locked", "signer_gone", "no_answer", "closed"])

export function appError(code, message) {
  const known = Object.hasOwn(WORDS, code) ? code : "internal"
  return Object.assign(new Error(message ?? WORDS[known] ?? OTHER), {
    fixed: true, appCode: known, ...(NO_ANSWER.has(known) ? { unreachable: true } : {}), ...(known === "cancelled" ? { cancelled: true } : {}),
  })
}

const newId = () => [...crypto.getRandomValues(new Uint8Array(16))].map(b => b.toString(16).padStart(2, "0")).join("")
/** Whether the person has just clicked or typed: the app may then show its password box again after they closed it. */
const tapped = () => globalThis.navigator?.userActivation?.isActive === true

/** Asks the app for one thing. -> its answer; throws appError. Any of `signals` stops waiting and closes the app's question. */
function send(op, fields, { ms, signals = [] } = {}) {
  const target = channel.target(), id = newId()
  const say = message => target.dispatchEvent(new CustomEvent(ASK_EVENT, { detail: JSON.stringify({ v: VERSION, ...message }) }))
  return new Promise((resolve, reject) => {
    const end = (settle, value) => { clearTimeout(timer); target.removeEventListener(ANSWER_EVENT, heard); for (const s of signals) s.removeEventListener("abort", stop); settle(value) }
    const giveUp = code => { end(reject, appError(code)); say({ id: newId(), op: "stop", stop: id }) }
    const stop = () => giveUp("closed")
    const heard = e => {
      let answer
      try { answer = JSON.parse(e.detail) } catch { return }
      if (answer?.id !== id || answer.v !== VERSION) return
      if (answer.ok === true) end(resolve, answer)
      else end(reject, appError(answer.error?.code))
    }
    const timer = setTimeout(() => giveUp("no_answer"), ms)
    if (signals.some(s => s.aborted)) return end(reject, appError("closed"))
    for (const s of signals) s.addEventListener("abort", stop)
    target.addEventListener(ANSWER_EVENT, heard)
    say({ id, op, tapped: tapped(), ...fields })
  })
}

/** sign, encrypt, decrypt. */
export const askApp = (op, fields, signals) => channel.here() ? send(op, fields, { ms: channel.answerMs, signals }) : Promise.reject(appError("no_answer"))
/** A step in the app's own window: add, move, backup, signout, delete. */
export const askAppScreen = (op, fields = {}) => channel.here() ? send(op, fields, { ms: channel.screenMs }) : Promise.reject(appError("no_answer"))

const HEX64 = /^[0-9a-f]{64}$/
/** The keys the app itself made, not ones brought in, and when: [{ pubkey, at }], `at` in seconds. Anything else is left out. */
const madeHere = (made, keys) => (Array.isArray(made) ? made : []).filter(m => keys.includes(m?.pubkey) && Number.isSafeInteger(m.at) && m.at > 0).map(({ pubkey, at }) => ({ pubkey, at }))
/** Whether the app is there, and whose keys it has. -> { keys: [pubkey], made }, or null: no app, or none that answers. */
export async function appHello() {
  if (!channel.here()) return null
  try {
    const answer = await send("hello", {}, { ms: channel.helloMs })
    answered = true
    const keys = Array.isArray(answer.keys) ? [...new Set(answer.keys.filter(k => HEX64.test(k)))] : []
    return { keys, made: madeHere(answer.made, keys) }
  } catch { return null }
}

/** Whether the app is known to be there: it answered this page before, even if it doesn't now. */
export const appAnsweredBefore = () => answered
