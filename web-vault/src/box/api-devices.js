// Box API, Devices area: the box and the owner's devices, two-scan pairing and Remove (haven-go internal/box
// routes_devices.go, routes_pairing.go). Shapes:
//   GET  devices        -> { box: { npub, name, approved, address }, devices: [{ npub, pubkey, name, role, approved,
//                           vouchedBy, pairedAt }], paired, hint, lists }   paired: the box's own paired set decides
//                           (Remove works); false while the owner's media server lists still do
//                           unsaved: true while the box can't write the list the mesh follows: a removed device still
//                           gets in, an added one doesn't
//   POST devices/remove { npub } -> { removed, devices }                   409 while the lists still decide
//   GET  pair           -> { state, run, code, box: { npub }, startedAt, expiresAt, device: { npub, name, role }, words: [4
//                           BIP-39 indexes], confirmText, refusal, acked, error }
//                           run: this pairing's ID, a new one with each start; an older box has none
//                           state: idle | waiting | hello | linked | expired | aborted | busy (another account's run, or the terminal's)
//   POST pair           -> the same; 409 while another account's pairing is live
//   POST pair/confirm   { role, device, run } -> the same; 409 when nothing waits or the run, the device (npub) or the
//                           role is not the one shown, 503 when the
//                           box's mesh is away or no relay took the answer (error says so)
//   POST pair/cancel    { run } -> the same; 409 when another pairing took its place
// pairConfirm and pairCancel take the status on screen, so an answer never counts for another tab's pairing.
/** `call`: api.js's signed caller, (method, name, payload) -> data. */
export const devicesApi = call => ({
  devices: () => call("GET", "devices"),
  removeDevice: npub => call("POST", "devices/remove", { npub }),
  pairStatus: () => call("GET", "pair"),
  pairStart: () => call("POST", "pair"),
  pairConfirm: ({ run, device }) => call("POST", "pair/confirm", { role: device.role, device: device.npub, ...(run && { run }) }),
  pairCancel: ({ run }) => call("POST", "pair/cancel", run ? { run } : undefined),
})
