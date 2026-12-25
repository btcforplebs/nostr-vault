// Box API, Update area (haven-go/internal/box/update_check.go). First account only. Nothing here installs anything
// except `update`, which runs the box's own NV_UPDATE_HOOK when it has one.
//   GET  update/check?t=<ms> -> { state: "checking", ... }    starts looking for a newer release, answers at once
//   GET  update?t=<ms> -> { state, running, runningUnknown, tag, page, version, notes, publishedAt, system, file, size,
//                           command, checkedAt, via, hook }
//     state: "idle" | "checking" | "current" | "available" (only this one has a command) | "noPackage" | "unsigned"
//            | "badSignature" | "badFile" | "unreachable" | "managed" (a store, `via`, updates the box)
//            | "docker" (never looks: a container doesn't know its version)
//   POST update       -> { started, manual, managed, via, from }       api.js
// `t` only makes each ask its own: the box takes a signature once, and two in a second for one address are the same one.
/** `call`: api.js's signed caller, (method, name, payload) -> data. */
export const updateApi = call => ({
  updateState: (t = Date.now()) => call("GET", `update?t=${t}`),
  checkUpdate: (t = Date.now()) => call("GET", `update/check?t=${t}`),
  update: () => call("POST", "update", {}),
})
