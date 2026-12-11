// One Vault sync per account at a time (Tron M1 on #3550). Pure, for the tests.

/**
 * Runs `pass` for `key` one at a time (the iPhone's CashuVaultSyncer.run): a call while one is running asks for one
 * more pass after it and shares its promise, so two syncs never plan, sign and publish the same proofs twice.
 * -> the last pass's result.
 */
const running = new Map() // key -> { again, done }
export function oneAtATime(key, pass) {
  const cur = running.get(key)
  if (cur) { cur.again = true; return cur.done }
  const entry = { again: false }
  entry.done = (async () => {
    let r
    do { entry.again = false; r = await pass() } while (entry.again)
    return r
  })().finally(() => running.delete(key))
  running.set(key, entry)
  return entry.done
}
