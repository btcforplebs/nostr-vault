// Calls: what may leave this browser about its network (Logen 2026-12-01: STUN only, no TURN ever; no candidate
// before Accept; never a host/LAN candidate). This is the one gate every outgoing SDP and ICE candidate passes, in
// the call machine, so the rule holds whatever the media code hands it.
// - A candidate may leave only if it is a server-reflexive one (`typ srflx`, the public address STUN saw) on a public
//   address. host (LAN or a browser's random .local name), prflx and relay (TURN) never leave.
// - A srflx candidate's `raddr`/`rport` name the local address it came from: they are rewritten to 0.0.0.0 / 0.
// - An SDP never carries candidates (they trickle as kind 25052, after Accept) and its c= / a=rtcp lines, which
//   can hold the default candidate's address, say 0.0.0.0.

const IPV4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/

/** A LAN, loopback, link-local, carrier-NAT (also Tailscale) or unspecified address: never sent. */
export function isPrivateAddress(addr) {
  const a = String(addr ?? "").toLowerCase().replace(/^\[|\]$/g, "")
  if (!a || a.endsWith(".local")) return true
  const m = IPV4.exec(a)
  if (m) {
    const [x, y] = [Number(m[1]), Number(m[2])]
    return x === 0 || x === 10 || x === 127 || (x === 169 && y === 254) || (x === 172 && y >= 16 && y <= 31) ||
      (x === 192 && y === 168) || (x === 100 && y >= 64 && y <= 127) || x >= 224
  }
  if (a.includes(":")) {
    if (a === "::" || a === "::1") return true
    if (/^f[cd]/.test(a) || /^fe[89ab]/.test(a)) return true // fc00::/7 unique local, fe80::/10 link-local
    const v4 = /::ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(a)
    return v4 ? isPrivateAddress(v4[1]) : false
  }
  return true // not an address we can read: keep it in
}

/** The parts of an ICE candidate line (RFC 8839): foundation component transport priority address port typ <type> … */
export function candidateParts(line) {
  const f = String(line ?? "").replace(/^a=/, "").replace(/^candidate:/, "").trim().split(/\s+/)
  if (f.length < 8 || f[6] !== "typ") return null
  return { address: f[4], port: f[5], type: f[7], fields: f }
}

/**
 * The candidate as it may leave, or null when it may not. `c`: an RTCIceCandidate or its init.
 * An empty candidate (end of gathering) never leaves either: it says nothing the other side needs.
 */
export function outgoingCandidate(c) {
  const parts = candidateParts(c?.candidate)
  if (!parts || parts.type !== "srflx" || isPrivateAddress(parts.address)) return null
  const f = [...parts.fields]
  const r = f.indexOf("raddr"); if (r > 0 && r + 1 < f.length) f[r + 1] = "0.0.0.0"
  const p = f.indexOf("rport"); if (p > 0 && p + 1 < f.length) f[p + 1] = "0"
  return { candidate: `candidate:${f.join(" ")}`, sdpMid: c.sdpMid ?? null, sdpMLineIndex: c.sdpMLineIndex ?? null }
}

/** An SDP as it may leave: no candidate lines, and no address in c= or a=rtcp. */
export function outgoingSdp(sdp) {
  return String(sdp ?? "").split(/\r\n|\n/)
    .filter(l => !/^a=candidate:/i.test(l) && !/^a=end-of-candidates/i.test(l))
    .map(l => l.replace(/^c=IN IP[46] \S+/, "c=IN IP4 0.0.0.0").replace(/^(a=rtcp:\d+) IN IP[46] \S+/, "$1 IN IP4 0.0.0.0"))
    .join("\r\n")
}
