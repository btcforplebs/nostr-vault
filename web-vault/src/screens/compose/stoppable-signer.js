// One send's signer, which can be stopped while the signer app still has the note: Discard (or Save Draft) then means
// it isn't posted, even when the request is approved later. A note already signed is on its way and can't be stopped.

/** `signer` for one send. -> { signEvent, stop(), stopped() }: after stop(), signEvent throws instead of asking, or
 *  instead of handing back what was signed. stop() after the note was handed back does nothing. */
export function stoppable(signer) {
  let stopped = false, handedBack = false
  const asking = new AbortController() // a remote signer being asked again (signer/signer-retry.js) isn't asked any more
  const check = () => { if (stopped) throw new Error("Stopped: the note wasn't posted.") }
  return {
    signEvent: async template => {
      check()
      const event = await signer.signEvent(template, { signal: asking.signal }).catch(e => { check(); throw e })
      check()
      handedBack = true
      return event
    },
    stop: () => { if (!handedBack) { stopped = true; asking.abort() } },
    stopped: () => stopped,
  }
}
