import Foundation

/// Which media links may go in something other people read. A server on the
/// home network or the mesh gets its copy of a file, but its link opens only
/// for the owner, so it is never the one a post, message or profile carries.
enum PublicMediaLink {
    /// True for a link on a public host: not this device, the home network,
    /// Tailscale or a `.fips` name. A Vault with a public name counts.
    static func opensForEveryone(_ link: URL) -> Bool {
        PrivateHostGuard.allows(link) && !HavenConfig.isHomeNetworkServer(link.absoluteString)
    }

    /// The servers whose links can open for everyone, in their order.
    static func publicServers(_ servers: [String]) -> [String] {
        servers.filter { server in URL(string: server).map(opensForEveryone) ?? false }
    }

    /// The servers that took a file, across tries, so a second one goes only
    /// to those that didn't.
    final class Copies: @unchecked Sendable {
        private let lock = NSLock()
        private var servers: Set<String> = []

        func add(_ server: String) { lock.withLock { _ = servers.insert(server) } }
        func missing(from all: [String]) -> [String] { lock.withLock { all.filter { !servers.contains($0) } } }
    }

    /// Uploads to every server at once and returns the first link everyone can
    /// open; the rest finish in the background (`FirstAnswer`). nil once every
    /// server has finished without one.
    static func first(
        servers: [String],
        copies: Copies = Copies(),
        running: FirstAnswer.JobGroup = FirstAnswer.JobGroup(),
        onLate: (@Sendable (Int, URL?) -> Void)? = nil,
        onAllDone: (@Sendable () -> Void)? = nil,
        upload: @escaping @Sendable (Int, String) async -> URL?
    ) async -> URL? {
        let jobs: [@Sendable () async -> URL?] = servers.enumerated().map { index, server in
            {
                guard let link = await upload(index, server) else { return nil }
                copies.add(server)
                return opensForEveryone(link) ? link : nil
            }
        }
        return await FirstAnswer.first(jobs, running: running, onLate: onLate, onAllDone: onAllDone)
    }
}
