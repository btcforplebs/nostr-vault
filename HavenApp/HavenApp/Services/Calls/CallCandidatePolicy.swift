import Foundation

/// Logen's rules for what a call may reveal (go 26ee9eed):
/// - no TURN ever: `relay` candidates are neither sent nor used;
/// - no LAN candidate ever: `host` candidates and any private, link-local,
///   loopback or `.local` address are dropped, and a server-reflexive
///   candidate's `raddr`/`rport` (the LAN address it was mapped from) is
///   blanked to `0.0.0.0 0`, as browsers do;
/// - no candidate before Accept: SDP offers and answers carry no candidate
///   and no address at all; candidates only trickle as kind 25052 once the
///   call is connecting (`CallStateMachine` holds them until then).
/// Pure Foundation (MediaLogicTests). Android twin: CallCandidatePolicy.kt.
enum CallCandidatePolicy {

    /// The candidate as it may be sent to the peer, or nil when it must not
    /// leave the device.
    static func outgoing(_ candidate: NIPACIceCandidate) -> NIPACIceCandidate? {
        guard let parsed = Parsed(candidate.candidate), parsed.isSendable else { return nil }
        return NIPACIceCandidate(candidate: parsed.blankingRelatedAddress(),
                                 sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex)
    }

    /// Whether a candidate from the peer may be handed to WebRTC: public
    /// server-reflexive UDP only. A `relay` (TURN) path is never used, and a
    /// `host` candidate would only send checks into someone's LAN.
    static func incomingAllowed(_ candidate: NIPACIceCandidate) -> Bool {
        Parsed(candidate.candidate)?.isSendable ?? false
    }

    /// An SDP offer or answer with every address taken out: no
    /// `a=candidate` lines, no `a=end-of-candidates`, no `a=rtcp` address,
    /// every `c=` line and the `o=` origin set to a placeholder. ICE
    /// credentials, codecs and the DTLS fingerprint stay.
    static func scrubSDP(_ sdp: String) -> String {
        let separator = sdp.contains("\r\n") ? "\r\n" : "\n"
        var lines: [String] = []
        for raw in sdp.components(separatedBy: separator) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.hasPrefix("a=candidate:") || line.hasPrefix("a=end-of-candidates")
                || line.hasPrefix("a=rtcp:") || line.hasPrefix("a=remote-candidates") {
                continue
            }
            if line.hasPrefix("c=IN IP6 ") || line.hasPrefix("c=IN IP4 ") {
                lines.append("c=IN IP4 0.0.0.0")
                continue
            }
            if line.hasPrefix("o=") {
                var parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 6 {
                    parts[4] = "IP4"
                    parts[5] = "127.0.0.1"
                    lines.append(parts.joined(separator: " "))
                    continue
                }
            }
            lines.append(line)
        }
        return lines.joined(separator: separator)
    }

    /// True when the SDP carries an address a scrub would remove.
    static func sdpRevealsAddress(_ sdp: String) -> Bool {
        scrubSDP(sdp) != sdp
    }

    /// The fields of `candidate:<foundation> <component> <transport>
    /// <priority> <address> <port> typ <type> [raddr <a> rport <p>] ...`.
    struct Parsed {
        let fields: [String]
        let transport: String
        let address: String
        let type: String

        init?(_ line: String) {
            var text = line
            if text.hasPrefix("a=") { text.removeFirst(2) }
            guard text.hasPrefix("candidate:") else { return nil }
            let fields = text.split(separator: " ").map(String.init)
            guard fields.count >= 8, fields[6] == "typ" else { return nil }
            self.fields = fields
            self.transport = fields[2].lowercased()
            self.address = fields[4]
            self.type = fields[7].lowercased()
        }

        var isSendable: Bool {
            type == "srflx" && transport == "udp" && CallAddress.isPublic(address)
        }

        func blankingRelatedAddress() -> String {
            var out = fields
            if let i = out.firstIndex(of: "raddr"), i + 1 < out.count { out[i + 1] = "0.0.0.0" }
            if let i = out.firstIndex(of: "rport"), i + 1 < out.count { out[i + 1] = "0" }
            return out.joined(separator: " ")
        }
    }
}

/// Whether an address is a public internet address: not private (RFC 1918,
/// CGNAT 100.64/10, ULA fc00::/7), link-local, loopback, unspecified,
/// multicast, or an mDNS `.local` name.
enum CallAddress {
    static func isPublic(_ address: String) -> Bool {
        let a = address.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if a.hasSuffix(".local") || a.isEmpty { return false }
        if a.contains(":") { return isPublicIPv6(a) }
        let octets = a.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4, a.split(separator: ".").count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (127, _): return false
        case (100, 64...127): return false
        case (169, 254): return false
        case (172, 16...31): return false
        case (192, 168): return false
        case (224...255, _): return false
        default: return true
        }
    }

    private static func isPublicIPv6(_ a: String) -> Bool {
        if a == "::" || a == "::1" { return false }
        if a.hasPrefix("::ffff:") { return isPublic(String(a.dropFirst(7))) }
        guard let first = a.split(separator: ":").first, let head = UInt16(first, radix: 16) else { return false }
        if head & 0xfe00 == 0xfc00 { return false }   // fc00::/7 ULA
        if head & 0xffc0 == 0xfe80 { return false }   // fe80::/10 link-local
        if head & 0xff00 == 0xff00 { return false }   // multicast
        return head & 0xe000 == 0x2000                // global unicast 2000::/3
    }
}
