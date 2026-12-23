import Foundation

/// The loopback proxy's pure parts (`FipsNodeStreamProxy`): the path token
/// Go's WebSocket must carry, and the request line the signer's door sees.
enum FipsNodeStreamLogic {
    /// The end of an HTTP request head, and the most we read looking for it.
    static let headEnd = Data("\r\n\r\n".utf8)
    static let maxHead = 8192

    /// The head with `/<token>` taken off the request line's path, or nil
    /// when the request isn't `GET /<token>[/…|?…] HTTP/1.x` (another local
    /// app that found the port gets nothing).
    static func rewrite(head: Data, token: String, methods: Set<String> = ["GET"]) -> Data? {
        guard let text = String(data: head, encoding: .utf8),
              let lineEnd = text.range(of: "\r\n") else { return nil }
        let parts = text[..<lineEnd.lowerBound].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, methods.contains(String(parts[0])), parts[2].hasPrefix("HTTP/1.") else { return nil }
        let path = String(parts[1]), prefix = "/" + token
        guard path == prefix || path.hasPrefix(prefix + "/") || path.hasPrefix(prefix + "?") else { return nil }
        var rest = String(path.dropFirst(prefix.count))
        if !rest.hasPrefix("/") { rest = "/" + rest }
        return Data("\(parts[0]) \(rest) \(parts[2])".utf8) + Data(text[lineEnd.lowerBound...].utf8)
    }

    /// One request to an Archy vault, as its door sees it, and how many body
    /// bytes may follow it.
    struct VaultHead: Equatable {
        let head: Data
        let body: Int64
    }

    static let vaultMethods: Set<String> = ["GET", "HEAD", "PUT", "POST", "DELETE"]
    private static let hopHeaders: Set<String> = ["connection", "keep-alive", "proxy-connection", "te", "upgrade"]

    /// The head of `<method> /<token>/… HTTP/1.1` with the token taken off,
    /// or nil for anything else. A connection carries one request: only its
    /// first head is rewritten, so a second would take the token to the
    /// vault. `Connection: close` ends it, and `body` says where it ends.
    /// A chunked body has no such length and is refused.
    static func vaultRewrite(head: Data, token: String) -> VaultHead? {
        // Trimmed as bytes: "\r\n" is one Character in Swift.
        guard head.suffix(4) == headEnd, let text = String(data: head.dropLast(4), encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let prefix = "/" + token
        guard parts.count == 3, vaultMethods.contains(parts[0]), parts[2] == "HTTP/1.1",
              parts[1].hasPrefix(prefix + "/") else { return nil }
        var body: Int64?
        var kept: [String] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t"),
                  !line.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) else { return nil }
            let name = line[..<colon].lowercased()
            if hopHeaders.contains(name) { continue }
            if name == "transfer-encoding" { return nil }
            if name == "content-length" {
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard body == nil, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let n = Int64(value) else { return nil }
                body = n
            }
            kept.append(line)
        }
        kept.append("Connection: close")
        let out = ["\(parts[0]) \(parts[1].dropFirst(prefix.count)) HTTP/1.1"] + kept
        return VaultHead(head: Data((out.joined(separator: "\r\n") + "\r\n\r\n").utf8), body: body ?? 0)
    }

    /// The base an Archy vault is reached at.
    static func vaultBase(port: UInt16, token: String) -> URL? { URL(string: "http://127.0.0.1:\(port)/\(token)") }

    /// The node's answer to `token\n` is exactly `proof\n`.
    static func proofOK(_ line: Data, proof: String) -> Bool { line == Data((proof + "\n").utf8) }

    /// The ws URL Go logs in with.
    static func websocketURL(port: UInt16, token: String) -> String { "ws://127.0.0.1:\(port)/\(token)" }
}
