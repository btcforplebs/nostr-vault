// Reads one relay for as long as its page is open: the groups it lists, the open ones' newest message, who is in voice,
// and what it runs. Your own groups come from net/groups.js, which signs in where it has to; this never does. Apple
// twin: Services/Groups/RelayPageReader.swift.
import { groupBook, lastFilters, LIST_FILTERS, VOICE_FILTERS } from "./relay-page.js"
import { askInfo, askServices, mayAsk, openSocket } from "./relay-page-checks.js"
import { keepAnswer, keepInfo, keptAnswer, keptInfo } from "./relay-page-store.js"

/** `onChange({ info, groups, listed, unreachable, answer })`: `listed` once the relay's list is in (or refused), `answer`
 *  null while its services are being found out. -> stop() */
export function readRelayPage(relay, onChange, { store = globalThis.localStorage, net = { mayAsk, askInfo, askServices, openSocket } } = {}) {
  const ctl = new AbortController(), kept = keptAnswer(relay, Date.now(), store)
  let state = { info: keptInfo(relay, store), groups: [], listed: false, unreachable: false, answer: kept }, socket = null, drawing = null
  const set = next => { if (!ctl.signal.aborted) onChange(state = { ...state, ...next }) }
  const stop = () => { ctl.abort(); clearTimeout(drawing); socket?.close() }
  ;(async () => {
    if (!net.mayAsk(relay)) return set({ unreachable: true, listed: true, answer: null })
    let { info } = state
    // A kept info page is as old as the answer kept with it; without an answer it is read again.
    if (!kept || !info) {
      info = (await net.askInfo(relay, { signal: ctl.signal })).info
      if (ctl.signal.aborted) return
      keepInfo(relay, info, Date.now(), store)
      set({ info: info ?? state.info })
    }
    const book = groupBook(relay, info?.key)
    // A list comes in as a burst: it is drawn a few times a second, not once per event.
    const draw = () => { clearTimeout(drawing); drawing = null; set({ groups: book.groups() }) }
    socket = net.openSocket(relay, {
      onOpen: () => { socket.ask("rp-list", LIST_FILTERS); socket.ask("rp-voice", VOICE_FILTERS) },
      onEvent: ev => { book.add(ev); drawing ??= setTimeout(draw, 200) },
      onEnd: sub => {
        if (sub !== "rp-list") return
        draw(); set({ listed: true })
        lastFilters(state.groups).forEach((filters, i) => socket.ask(`rp-last-${i}`, filters))
      },
      onGone: () => { if (!state.listed) set({ listed: true, unreachable: true }) },
    })
    if (kept) return
    if (!info) return set({ answer: { services: [], feeds: [] } })
    const { answer, complete } = await net.askServices(relay, info, { signal: ctl.signal })
    if (ctl.signal.aborted) return
    if (complete) keepAnswer(relay, answer, Date.now(), store)
    set({ answer })
  })()
  return stop
}
