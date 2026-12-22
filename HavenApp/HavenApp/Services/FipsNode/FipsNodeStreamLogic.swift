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

    /// The node's answer to `token\n` is exactly `proof\n`.
    static func proofOK(_ line: Data, proof: String) -> Bool { line == Data((proof + "\n").utf8) }

    /// The ws URL Go logs in with.
    static func websocketURL(port: UInt16, token: String) -> String { "ws://127.0.0.1:\(port)/\(token)" }
}
