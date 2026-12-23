// One change to a list at a time. A follow, block, mute or bookmark reads the newest copy of its list, edits it, and
// signs the whole list again, so two at once both start from the same copy and the later one drops the earlier's change
// (web bug hunt 2026-12-22, #2). A change made while another is going out waits for it, then reads the list with that
// change in it. One that fails lets the next start all the same.
const last = new Map() // list -> the change asked for last, never rejecting

/** Runs `change` once every earlier change to `list` (e.g. "3:<pubkey>") has ended. -> what `change` gives or throws */
export function inTurn(list, change) {
  const mine = (last.get(list) ?? Promise.resolve()).then(change)
  const ended = mine.then(() => {}, () => {}).then(() => { if (last.get(list) === ended) last.delete(list) })
  last.set(list, ended)
  return mine
}
