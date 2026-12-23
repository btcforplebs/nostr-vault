import Foundation

/// Reads an app source file, for tests that pin how a view or service this
/// package can't build is wired to a rule it can (`DMSystemAlertWiringTests`).
enum AppSource {
    static func read(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    struct Missing: Error { let text: String }

    /// The text from `start` up to the next `end` after it.
    static func part(of path: String, from start: String, to end: String) throws -> String {
        let source = try read(path)
        guard let from = source.range(of: start) else { throw Missing(text: start) }
        let rest = source[from.lowerBound...]
        guard let to = rest.range(of: end) else { throw Missing(text: end) }
        return String(rest[..<to.lowerBound])
    }
}
