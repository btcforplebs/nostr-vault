// Box API, "Check well-known relays for messages" (haven-go/internal/box/routes_well_known.go): the engine keeps the
// setting and does the check, one for everyone on the box. First account only.
//   GET  well-known-relays               -> { on, ready, relays }          ready false: the setting can't be told yet
//   POST well-known-relays { on: true }  -> { saved, on, ready, relays }   saved false: `on` says how it is now
//   400 a bad body, 409 while a Move runs, 503 while the engine isn't running
// `t` only makes each ask its own: the box takes a signature once, and two in a second for one address are the same one.
const PATH = "well-known-relays"

/** An answer that doesn't say on or off is no answer: the switch must never guess. */
function known(r) {
  if (typeof r?.on !== "boolean") throw new Error("The box's answer couldn't be read.")
  return { on: r.on, ready: r.ready === true, relays: (Array.isArray(r.relays) ? r.relays : []).filter(u => typeof u === "string"), ...(r.saved !== undefined && { saved: r.saved === true }) }
}

/** `call`: api.js's signed caller, (method, name, payload) -> data. */
export const relaysApi = call => ({
  wellKnownRelays: (t = Date.now()) => call("GET", `${PATH}?t=${t}`).then(known),
  setWellKnownRelays: (on, t = Date.now()) => call("POST", `${PATH}?t=${t}`, { on: !!on }).then(known),
})
