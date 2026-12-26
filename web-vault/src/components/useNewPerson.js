// Whether the signed-in account is someone the Linux app just made a key for (net/new-person.js).
import { useEffect, useState } from "preact/hooks"
import { endNewPerson, mayBeNew, newPerson } from "../net/new-person.js"

/** -> [person, leave]. `person`: undefined while the app is asked, null for everyone else, or { at, existing }.
 *  `leave()`: the steps are done with, and the app opens. Main holds the vault's start until it is null. */
export function useNewPerson(session) {
  const [found, setFound] = useState({}) // whose answer it is, so one account's is never used for another
  const pubkey = session?.pubkey
  useEffect(() => {
    if (!mayBeNew(session)) return
    let live = true
    newPerson(session).catch(() => null).then(person => {
      if (!live) return
      setFound({ pubkey, person })
      person?.existing.then(yes => { if (yes && live) { endNewPerson(pubkey); setFound({ pubkey, person: null }) } })
    })
    return () => { live = false }
  }, [pubkey, session?.method])
  const person = found.pubkey === pubkey && pubkey ? found.person : mayBeNew(session) ? undefined : null
  return [person, () => setFound({ pubkey, person: null })]
}
