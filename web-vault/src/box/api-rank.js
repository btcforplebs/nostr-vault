// Box API, the box's own trust ranking (haven-go/internal/box/routes_trust_rank.go). First account only.
// `t` only makes each ask its own: the box takes a signature once, and two in a second for one address are the same one.
//   GET trust-rank?since=<builtAt>&t=<ms> -> { state: "ready", builtAt, ranking: {...} }  newer than `since`
//                                     { state: "same", builtAt }                    nothing newer
//                                     { state: "none", why: "working" | "off" | "" }
//                                     { state: "damaged" } | { state: "tooBig" }
/** `call`: api.js's signed caller, (method, name, payload) -> data. */
export const rankApi = call => ({
  trustRank: (since = 0, t = Date.now()) => call("GET", `trust-rank?since=${since}&t=${t}`),
})
